# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Error.Invalid.Inference.CodecMismatch do
  @moduledoc """
  A model's codec doesn't fit the artefact the runtime loaded: it expects
  inputs or outputs the model doesn't have.

  `expected` is the codec's own account of what it needs; `found` is a
  summary of the runtime's `BB.Inference.Description`.
  """
  use BB.Error,
    class: :invalid,
    fields: [:model, :codec, :expected, :found]

  @type t :: %__MODULE__{model: atom(), codec: module(), expected: String.t(), found: String.t()}

  defimpl BB.Error.Severity do
    def severity(_), do: :error
  end

  def message(error) do
    "#{inspect(error.codec)} does not fit model #{inspect(error.model)}. " <>
      "Expected: #{error.expected}. Found: #{error.found}."
  end
end
