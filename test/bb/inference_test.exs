# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.InferenceTest do
  use ExUnit.Case, async: false

  alias BB.Dsl.Info
  alias BB.Error.Invalid.Inference.{ArtefactMissing, CodecMismatch, LoadFailed}
  alias BB.Error.State.Inference.{ModelNotRunning, ModelUnavailable}
  alias BB.Inference.{Description, LoadedModel}
  alias BB.Inference.Test.{FakeRuntime, MismatchRobot, MissingArtefactRobot, Robot}
  alias BB.Inference.Test.SimulatedModelRobot
  alias BB.Message
  alias BB.Safety.HardwareError

  setup do
    :persistent_term.put({FakeRuntime, :unloads}, self())

    on_exit(fn ->
      for gate <- [:robot, :simulated_model_robot, :mismatch_robot, :missing_artefact_robot],
          do: FakeRuntime.release(gate)

      :persistent_term.erase({FakeRuntime, :unloads})
    end)
  end

  describe "the model declaration" do
    test "is lowered into a controller that defaults to being omitted in simulation" do
      controller = Enum.find(Info.controllers(MismatchRobot), &(&1.name == :doubler))

      assert %{simulation: :omit, child_spec: {BB.Inference.ModelController, [model: model]}} =
               controller

      assert model.source == "test/fixtures/model.bin"
    end

    test "carries the codec's options with its defaults applied" do
      [model] = BB.Inference.models(MismatchRobot)
      assert model.codec == {BB.Inference.Test.FakeCodec, [offset: 0]}

      [model] = BB.Inference.models(Robot)
      assert model.codec == {BB.Inference.Test.FakeCodec, [offset: 1]}
    end
  end

  describe "a running model" do
    test "loads after the robot has started, and serves its description and labels" do
      FakeRuntime.hold(:robot)
      start_supervised!(Robot)

      assert_receive {:fake_runtime, :load, :robot, loader}
      FakeRuntime.answer(loader, :ok)

      assert {:ok, %LoadedModel{name: :doubler, labels: ["one", "two"]} = loaded} =
               BB.Inference.loaded_model(Robot, :doubler)

      assert %Description{inputs: [%{name: "x"}], outputs: [%{name: "y"}], runtime: FakeRuntime} =
               loaded.description

      assert loaded.codec_state == %{offset: 1}
    end

    test "is loaded from the artefact the compiler placed in priv" do
      start_supervised!(Robot)
      {:ok, _loaded} = BB.Inference.loaded_model(Robot, :doubler)

      handle = :sys.get_state(BB.Process.whereis(Robot, :doubler)).user_state.handle

      assert handle.path ==
               Application.app_dir(:bb_inference, [
                 "priv",
                 "bb_inference",
                 "BB.Inference.Test.Robot",
                 "doubler.bin"
               ])
    end

    test "runs raw tensors" do
      start_supervised!(Robot)

      assert {:ok, %{"y" => y}} =
               BB.Inference.run(Robot, :doubler, %{"x" => Nx.tensor([[1.0, 2.0, 3.0]])})

      assert Nx.to_flat_list(y) == [2.0, 4.0, 6.0]
    end

    test "infers through its codec, for a component that names it" do
      start_supervised!(Robot)

      assert {:ok, [3.0, 5.0, 7.0]} =
               BB.Process.call(Robot, :user, {:double, [1.0, 2.0, 3.0]})
    end

    test "names the robot and model on every stage's stop event" do
      test_pid = self()
      handler = "#{inspect(__MODULE__)}-stop-metadata"

      :telemetry.attach_many(
        handler,
        for(stage <- [:encode, :run, :decode], do: [:bb, :inference, stage, :stop]),
        fn event, _measurements, metadata, _config -> send(test_pid, {event, metadata}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
      start_supervised!(Robot)

      assert {:ok, _} = BB.Process.call(Robot, :user, {:double, [1.0, 2.0, 3.0]})

      for stage <- [:encode, :run, :decode] do
        assert_receive {[:bb, :inference, ^stage, :stop], %{robot: Robot, model: :doubler}}
      end
    end

    test "reports a runtime that raises as an error rather than crashing" do
      start_supervised!(Robot)
      pid = BB.Process.whereis(Robot, :doubler)

      assert {:error, %ArgumentError{}} =
               BB.Inference.run(Robot, :doubler, %{"wrong" => Nx.tensor([1.0])})

      assert BB.Process.whereis(Robot, :doubler) == pid
    end

    test "is unloaded when the robot stops" do
      start_supervised!(Robot)
      {:ok, _loaded} = BB.Inference.loaded_model(Robot, :doubler)

      stop_supervised!(Robot)
      assert_receive {:fake_runtime, :unload, :robot}
    end
  end

  describe "a model that cannot load" do
    test "reports the error, then latches the robot in :error once the restart budget is spent" do
      FakeRuntime.hold(:robot)
      start_supervised!(Robot)
      BB.subscribe(Robot, [:state_machine])
      BB.subscribe(Robot, [:safety, :error])

      attempts = fail_loads(:robot, {:error, :corrupt})

      assert attempts > 1
      assert BB.Safety.state(Robot) == :error

      assert_received {:bb, [:safety, :error],
                       %Message{
                         payload: %HardwareError{
                           path: [:doubler],
                           error: %LoadFailed{model: :doubler, reason: :corrupt}
                         }
                       }}
    end

    test "is tried again when the fault is acknowledged, and the robot recovers" do
      FakeRuntime.hold(:robot)
      start_supervised!(Robot)
      BB.subscribe(Robot, [:state_machine])
      fail_loads(:robot, {:error, :corrupt})

      FakeRuntime.release(:robot)
      assert :ok = BB.Safety.force_disarm(Robot)

      assert BB.Safety.state(Robot) == :disarmed
      assert {:ok, %LoadedModel{}} = BB.Inference.loaded_model(Robot, :doubler)
    end

    test "logs one line per attempt, without the controller's state" do
      FakeRuntime.hold(:robot)
      start_supervised!(Robot)
      BB.subscribe(Robot, [:state_machine])

      log =
        ExUnit.CaptureLog.capture_log(fn -> fail_loads(:robot, {:error, :corrupt}) end)

      assert log =~ "BB.Inference.Test.Robot model :doubler failed to load"
      refute log =~ "GenServer"
      refute log =~ "user_state"
      refute log =~ "labels"
    end

    test "is reported to a component waiting for it" do
      FakeRuntime.hold(:robot)
      start_supervised!(Robot)
      assert_receive {:fake_runtime, :load, :robot, loader}

      # Answer only once the call is in the model's mailbox, so it is waiting
      # on this attempt rather than the next.
      controller = BB.Process.whereis(Robot, :doubler)
      :erlang.trace(controller, true, [:receive])
      waiting = Task.async(fn -> BB.Inference.loaded_model(Robot, :doubler) end)
      assert_receive {:trace, ^controller, :receive, {:"$gen_call", _from, :loaded_model}}
      :erlang.trace(controller, false, [:receive])

      FakeRuntime.answer(loader, {:error, :corrupt})

      assert {:error, %ModelUnavailable{model: :doubler} = error} = Task.await(waiting)
      assert Exception.message(error) =~ "stopped before answering"
    end

    test "whose codec doesn't fit says what was expected and what was found" do
      start_supervised!(MismatchRobot)
      BB.subscribe(MismatchRobot, [:safety, :error])

      assert_receive {:bb, [:safety, :error],
                      %Message{payload: %HardwareError{error: %CodecMismatch{} = error}}}

      assert Exception.message(error) ==
               "BB.Inference.Test.FakeCodec does not fit model :doubler. " <>
                 ~s(Expected: one output named "y". Found: inputs x {?, 3} f32; outputs z {1} u8.)
    end

    test "whose artefact is missing says where it was looked for" do
      path =
        Application.app_dir(:bb_inference, [
          "priv",
          "bb_inference",
          "BB.Inference.Test.MissingArtefactRobot",
          "doubler.bin"
        ])

      File.rm!(path)
      on_exit(fn -> File.cp!("test/fixtures/model.bin", path) end)

      start_supervised!(MissingArtefactRobot)
      BB.subscribe(MissingArtefactRobot, [:safety, :error])

      assert_receive {:bb, [:safety, :error],
                      %Message{payload: %HardwareError{error: %ArtefactMissing{} = error}}}

      assert error.artefact_path == path
      assert Exception.message(error) =~ "check `mix compile` for a bb_inference warning"
    end
  end

  describe "in simulation" do
    test "a model is omitted, and a component naming it is told why" do
      start_supervised!({Robot, simulation: :kinematic})

      assert BB.Process.whereis(Robot, :doubler) == :undefined

      assert {:error, %ModelNotRunning{simulation: :kinematic} = error} =
               BB.Process.call(Robot, :user, {:double, [1.0]})

      assert Exception.message(error) =~ "Declare the model with `simulation :start`"
    end

    test "a model declared with `simulation :start` runs" do
      start_supervised!({SimulatedModelRobot, simulation: :kinematic})

      assert {:ok, [2.0]} = BB.Process.call(SimulatedModelRobot, :user, {:double, [1.0]})
    end
  end

  # Answers every load attempt with `result` until the robot reaches
  # `:error`, and returns how many attempts there were.
  defp fail_loads(gate, result, attempts \\ 0) do
    receive do
      {:fake_runtime, :load, ^gate, loader} ->
        FakeRuntime.answer(loader, result)
        fail_loads(gate, result, attempts + 1)

      {:bb, [:state_machine], %Message{payload: %{to: :error}}} ->
        attempts
    end
  end
end
