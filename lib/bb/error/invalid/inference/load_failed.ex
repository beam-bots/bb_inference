# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Error.Invalid.Inference.LoadFailed do
  @moduledoc """
  A model's runtime could not load its artefact.

  `reason` is whatever the runtime returned from `c:BB.Inference.Runtime.load/2`.
  """
  use BB.Error,
    class: :invalid,
    fields: [:model, :runtime, :reason]

  @type t :: %__MODULE__{model: atom(), runtime: module(), reason: term()}

  defimpl BB.Error.Severity do
    def severity(_), do: :error
  end

  def message(error) do
    "#{inspect(error.runtime)} could not load model #{inspect(error.model)}: " <>
      inspect(error.reason)
  end
end
