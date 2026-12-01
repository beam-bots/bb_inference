# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Test.Doubler do
  @moduledoc """
  A component that names a `:doubling` model, and runs it when called with
  `{:double, values}`.
  """
  use BB.Controller,
    options_schema: [
      model: [type: BB.Inference.model_ref(:doubling), required: true, doc: "The model to run"]
    ]

  @impl BB.Controller
  def init(opts), do: {:ok, %{robot: Keyword.fetch!(opts, :bb).robot, model: opts[:model]}}

  @impl BB.Controller
  def handle_call({:double, values}, _from, state) do
    reply =
      with {:ok, loaded} <- BB.Inference.loaded_model(state.robot, state.model) do
        BB.Inference.infer(state.robot, loaded, values)
      end

    {:reply, reply, state}
  end
end

defmodule BB.Inference.Test.Robot do
  @moduledoc false
  use BB, extensions: [BB.Inference]

  inference do
    model :doubler do
      runtime {BB.Inference.Test.FakeRuntime, gate: :robot}
      source "test/fixtures/model.bin"
      sha256 "d47f9e198e81303969bd933f3e8ded6629ab755dd207412a726d30b5d7595280"
      codec {BB.Inference.Test.FakeCodec, offset: 1}
      labels ["one", "two"]
    end
  end

  controllers do
    controller :user, {BB.Inference.Test.Doubler, model: :doubler}, simulation: :start
  end

  topology do
    link :base
  end
end

defmodule BB.Inference.Test.SimulatedModelRobot do
  @moduledoc false
  use BB, extensions: [BB.Inference]

  inference do
    model :doubler do
      runtime {BB.Inference.Test.FakeRuntime, gate: :simulated_model_robot}
      source "test/fixtures/model.bin"
      codec BB.Inference.Test.FakeCodec
      simulation :start
    end
  end

  controllers do
    controller :user, {BB.Inference.Test.Doubler, model: :doubler}, simulation: :start
  end

  topology do
    link :base
  end
end

defmodule BB.Inference.Test.MismatchRobot do
  @moduledoc false
  use BB, extensions: [BB.Inference]

  inference do
    model :doubler do
      runtime {BB.Inference.Test.FakeRuntime,
               gate: :mismatch_robot,
               outputs: [%BB.Inference.Description.Tensor{name: "z", shape: {1}, type: {:u, 8}}]}

      source "test/fixtures/model.bin"
      codec BB.Inference.Test.FakeCodec
    end
  end

  topology do
    link :base
  end
end

defmodule BB.Inference.Test.MissingArtefactRobot do
  @moduledoc false
  use BB, extensions: [BB.Inference]

  inference do
    model :doubler do
      runtime {BB.Inference.Test.FakeRuntime, gate: :missing_artefact_robot}
      source "test/fixtures/model.bin"
      codec BB.Inference.Test.FakeCodec
    end
  end

  topology do
    link :base
  end
end

defmodule BB.Inference.Test.Sensor do
  @moduledoc false
  use BB.Sensor

  @impl BB.Sensor
  def init(_opts), do: {:ok, %{}}
end

defmodule BB.Inference.Test.Reader do
  @moduledoc "An estimator that names a `:doubling` model."
  use BB.Estimator,
    options_schema: [
      model: [type: BB.Inference.model_ref(:doubling), required: true, doc: "The model to run"]
    ]

  @impl BB.Estimator
  def init(opts), do: {:ok, %{model: opts[:model]}}

  @impl BB.Estimator
  def handle_input(_message, state), do: {:noreply, state}
end
