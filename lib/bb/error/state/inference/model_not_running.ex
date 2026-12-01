# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Error.State.Inference.ModelNotRunning do
  @moduledoc """
  A component asked for a model that no process is running.

  In simulation this is the default: a model is lowered into a controller,
  and controllers are omitted in simulation unless declared otherwise. A
  model declared with `simulation :start` runs in simulation too. Outside
  simulation, the model's process has stopped - usually because it failed to
  load and the topology supervisor gave up restarting it.
  """
  use BB.Error,
    class: :state,
    fields: [:robot, :model, :simulation]

  @type t :: %__MODULE__{robot: module(), model: atom(), simulation: atom() | nil}

  defimpl BB.Error.Severity do
    def severity(_), do: :error
  end

  def message(%{simulation: nil} = error) do
    "Model #{inspect(error.model)} on #{inspect(error.robot)} is not running. " <>
      "It may have failed to load; see the log for why."
  end

  def message(error) do
    "Model #{inspect(error.model)} on #{inspect(error.robot)} is not running: the robot is " <>
      "in #{inspect(error.simulation)} simulation, and models are omitted in simulation. " <>
      "Declare the model with `simulation :start` to run it in simulation."
  end
end
