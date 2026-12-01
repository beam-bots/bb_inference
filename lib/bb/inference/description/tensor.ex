# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Description.Tensor do
  @moduledoc """
  One input or output of a model.

  - `name` - what the model calls it; the key in `run/2`'s maps
  - `shape` - a tuple of dimensions, any of which may be `nil` where the model
    leaves it dynamic; `nil` if the runtime can't report a shape at all
  - `type` - the `Nx.Type` the runtime takes or gives, which for a quantised
    tensor is the raw integer type
  - `layout` - `:nchw`, `:nhwc` or another layout the runtime reports, or
    `nil` when it doesn't know
  - `quantisation` - how the raw values map to real ones, or `nil` if the
    tensor isn't quantised or the runtime can't say
  """

  alias BB.Inference.Quantisation

  defstruct [:name, :shape, :type, :layout, :quantisation]

  @type dimension :: non_neg_integer() | nil

  @type t :: %__MODULE__{
          name: String.t(),
          shape: tuple() | nil,
          type: Nx.Type.t() | nil,
          layout: atom() | nil,
          quantisation: Quantisation.t() | nil
        }

  @doc "A short summary for error messages: `images {1, 3, 416, 416} f32`."
  @spec summary(t()) :: String.t()
  def summary(%__MODULE__{} = tensor) do
    [tensor.name, shape(tensor.shape), type(tensor.type), quantised(tensor.quantisation)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp shape(nil), do: "(shape unknown)"

  defp shape(shape) do
    dims = shape |> Tuple.to_list() |> Enum.map_join(", ", &if(is_nil(&1), do: "?", else: &1))
    "{#{dims}}"
  end

  defp type(nil), do: "(type unknown)"
  defp type({kind, bits}), do: "#{kind}#{bits}"

  defp quantised(nil), do: nil
  defp quantised(%Quantisation{}), do: "quantised"
end
