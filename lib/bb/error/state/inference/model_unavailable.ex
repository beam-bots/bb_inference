# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Error.State.Inference.ModelUnavailable do
  @moduledoc """
  A call to a model's process didn't return: it stopped while the call was
  waiting - usually because it failed to load - or it didn't answer within
  the call's timeout.

  `reason` is the exit reason of the call.
  """
  use BB.Error,
    class: :state,
    fields: [:robot, :model, :reason]

  @type t :: %__MODULE__{robot: module(), model: atom(), reason: term()}

  defimpl BB.Error.Severity do
    def severity(_), do: :error
  end

  def message(%{reason: {:timeout, _call}} = error) do
    "Model #{inspect(error.model)} on #{inspect(error.robot)} didn't answer in time."
  end

  def message(error) do
    "Model #{inspect(error.model)} on #{inspect(error.robot)} stopped before answering: " <>
      reason(error.reason)
  end

  defp reason({{:shutdown, exception}, _call}) when is_exception(exception),
    do: Exception.message(exception)

  defp reason({reason, _call}), do: Exception.format_exit(reason)
  defp reason(reason), do: Exception.format_exit(reason)
end
