# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Description do
  @moduledoc """
  What a runtime could find out about a loaded model: its inputs and outputs,
  in the order the model declares them.

  Order matters. Two outputs can share a shape and a type - an SSD's classes
  and scores are both `{1, N}` floats - and then their position is the only
  thing that tells them apart.

  Every field a runtime cannot report is `nil`, never guessed. A dimension the
  model leaves dynamic is `nil` inside the shape.

  `runtime` is the runtime that loaded the model. The runtime leaves it unset;
  the model's process fills it in before fitting the codec, so a codec can
  hand work such as image preparation (`BB.Inference.Image`) to the runtime.
  """

  alias BB.Inference.Description.Tensor

  defstruct inputs: [], outputs: [], runtime: nil

  @type t :: %__MODULE__{inputs: [Tensor.t()], outputs: [Tensor.t()], runtime: module() | nil}

  @doc """
  A one-line summary for error messages:
  `inputs images {1, 3, 416, 416} f32; outputs output {1, 3549, 85} f32`.
  """
  @spec summary(t()) :: String.t()
  def summary(%__MODULE__{inputs: inputs, outputs: outputs}) do
    "inputs #{tensors(inputs)}; outputs #{tensors(outputs)}"
  end

  defp tensors([]), do: "(none)"
  defp tensors(tensors), do: Enum.map_join(tensors, ", ", &Tensor.summary/1)
end
