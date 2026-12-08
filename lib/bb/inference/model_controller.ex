# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.ModelController do
  @moduledoc """
  The controller each `model` is lowered into.

  `init/1` returns at once and the model loads in `handle_continue/2`, so the
  rest of the robot starts while a large artefact is still loading. A call
  made while it loads waits for it.

  ## When loading fails

  If the artefact is missing, the runtime can't load it, or the codec doesn't
  fit what the runtime describes, the controller reports the error through
  `BB.Safety.report_error/3`, logs one line saying why, and stops. Its
  supervisor restarts it, and each restart tries the load again. A model that
  keeps failing exhausts the restart budget, the topology supervisor stops,
  and the robot latches in `:error` with its infrastructure still running.
  `BB.Safety.force_disarm/1` acknowledges the fault and tries again.

  There is no back-off between attempts: they happen as fast as the
  supervisors restart the controller, so the artefact is loaded once per
  attempt before the robot reaches `:error`.

  It stops with a `{:shutdown, error}` reason. The supervisor restarts it all
  the same and counts it against the budget, but `GenServer` doesn't write a
  crash report for it, so the log isn't filled with the controller's state.

  ## Unloading

  The controller traps exits so that `c:BB.Inference.Runtime.unload/1`, where
  the runtime defines it, runs when the controller's supervisor shuts it down
  as well as when it stops of its own accord.
  """

  use BB.Controller,
    options_schema: [
      model: [
        type: {:struct, BB.Inference.Dsl.Model},
        required: true,
        doc: "The `model` declaration this controller runs"
      ]
    ]

  require Logger

  alias BB.Error.Invalid.Inference.{CodecMismatch, LoadFailed}
  alias BB.Inference.{Artefact, Description, LoadedModel}

  @impl BB.Controller
  def init(opts) do
    Process.flag(:trap_exit, true)
    %{robot: robot, path: path} = Keyword.fetch!(opts, :bb)

    {:ok, %{robot: robot, path: path, model: Keyword.fetch!(opts, :model), handle: nil},
     {:continue, :load}}
  end

  @impl BB.Controller
  def handle_continue(:load, state) do
    {runtime, runtime_opts} = module_and_options(state.model.runtime)

    with {:ok, path} <- Artefact.path(state.robot, state.model),
         {:ok, handle} <- load(runtime, path, runtime_opts, state.model) do
      state = %{state | handle: handle}

      case fit(%{runtime.describe(handle) | runtime: runtime}, state.model) do
        {:ok, loaded} -> {:noreply, Map.put(state, :loaded, loaded)}
        {:error, error} -> fail(error, state)
      end
    else
      {:error, error} -> fail(error, state)
    end
  end

  @impl BB.Controller
  def handle_call(:loaded_model, _from, state), do: {:reply, {:ok, state.loaded}, state}

  def handle_call({:run, inputs}, _from, state) do
    {runtime, _opts} = module_and_options(state.model.runtime)
    {:reply, run(runtime, state.handle, inputs), state}
  end

  @impl BB.Controller
  def handle_info({:EXIT, _pid, :normal}, state), do: {:noreply, state}
  def handle_info({:EXIT, _pid, reason}, state), do: {:stop, reason, state}

  @impl BB.Controller
  def terminate(_reason, %{handle: nil}), do: :ok

  def terminate(_reason, state) do
    {runtime, _opts} = module_and_options(state.model.runtime)
    if function_exported?(runtime, :unload, 1), do: runtime.unload(state.handle)
    :ok
  end

  defp load(runtime, path, opts, model) do
    case runtime.load(path, opts) do
      {:ok, handle} ->
        {:ok, handle}

      {:error, reason} ->
        {:error, LoadFailed.exception(model: model.name, runtime: runtime, reason: reason)}
    end
  end

  defp fit(description, model) do
    {codec, codec_opts} = module_and_options(model.codec)

    case codec.fit(description, codec_opts) do
      {:ok, codec_state} ->
        {:ok,
         %LoadedModel{
           name: model.name,
           description: description,
           codec: codec,
           codec_state: codec_state,
           labels: model.labels
         }}

      {:error, expected} ->
        {:error,
         CodecMismatch.exception(
           model: model.name,
           codec: codec,
           expected: expected,
           found: Description.summary(description)
         )}
    end
  end

  # A runtime that raises would otherwise crash this process, and the crash
  # report would carry the runtime handle and the codec's state.
  defp run(runtime, handle, inputs) do
    runtime.run(handle, inputs)
  rescue
    exception -> {:error, exception}
  end

  defp fail(error, state) do
    BB.Safety.report_error(state.robot, state.path, error)

    Logger.error(
      "#{inspect(state.robot)} model #{inspect(state.model.name)} failed to load: " <>
        Exception.message(error)
    )

    state = unload(state)
    {:stop, {:shutdown, error}, state}
  end

  defp unload(%{handle: nil} = state), do: state

  defp unload(state) do
    terminate(:shutdown, state)
    %{state | handle: nil}
  end

  defp module_and_options({module, opts}), do: {module, opts}
  defp module_and_options(module), do: {module, []}
end
