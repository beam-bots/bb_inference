# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Quantisation do
  @moduledoc """
  How a quantised tensor's raw integers map to real values:
  `real = (raw - zero_point) * scale`.

  Per-tensor quantisation has one `scale` and one `zero_point`, and `axis` is
  `nil`. Per-axis quantisation has a list of each, one per index along `axis`.

  Runtimes report quantisation and pass raw values through; they never
  convert. Converting a whole input or output tensor in Nx's binary backend is
  slow - hundreds of milliseconds for a camera frame - so a codec quantises
  its input while it is still an OpenCV matrix, and dequantises only the
  output values it actually reads, with `value/5`.
  """

  defstruct [:scale, :zero_point, :axis]

  @type t :: %__MODULE__{
          scale: float() | [float()],
          zero_point: integer() | [integer()],
          axis: non_neg_integer() | nil
        }

  @doc """
  Read element `index` of a tensor's raw binary and return its real value.

  `quantisation` is the tensor's `BB.Inference.Quantisation`, or `nil` for a
  tensor that isn't quantised, whose value is returned as it is. `shape` is
  only needed for per-axis quantisation, to find which index along the axis
  the element is at.
  """
  @spec value(binary(), non_neg_integer(), Nx.Type.t(), t() | nil, tuple() | nil) :: number()
  def value(binary, index, type, quantisation, shape \\ nil) do
    binary
    |> read(index, type)
    |> dequantise(quantisation, index, shape)
  end

  @doc """
  The real value of `raw`, the element at flat `index` of a tensor of `shape`.
  """
  @spec dequantise(number(), t() | nil, non_neg_integer(), tuple() | nil) :: number()
  def dequantise(raw, nil, _index, _shape), do: raw

  def dequantise(raw, %__MODULE__{axis: nil, scale: scale, zero_point: zero_point}, _, _),
    do: (raw - zero_point) * scale

  def dequantise(raw, %__MODULE__{axis: axis} = quantisation, index, shape)
      when is_tuple(shape) do
    channel = channel(index, axis, shape)
    (raw - Enum.at(quantisation.zero_point, channel)) * Enum.at(quantisation.scale, channel)
  end

  @doc """
  The affine step that quantises a real value: `raw = real * alpha + beta`,
  as `{alpha, beta}`. `nil` quantisation is the identity.

  Per-axis input quantisation isn't supported here; it raises.
  """
  @spec affine(t() | nil) :: {float(), float()}
  def affine(nil), do: {1.0, 0.0}

  def affine(%__MODULE__{axis: nil, scale: scale, zero_point: zero_point}),
    do: {1 / scale, zero_point * 1.0}

  def affine(%__MODULE__{} = quantisation),
    do:
      raise(
        ArgumentError,
        "per-axis input quantisation isn't supported: #{inspect(quantisation)}"
      )

  defp channel(index, axis, shape) do
    dims = Tuple.to_list(shape)
    stride = dims |> Enum.drop(axis + 1) |> Enum.product()
    index |> div(stride) |> rem(Enum.at(dims, axis))
  end

  defp read(binary, index, {:f, 32}),
    do: binary |> binary_part(index * 4, 4) |> then(fn <<v::float-native-32>> -> v end)

  defp read(binary, index, {:f, 64}),
    do: binary |> binary_part(index * 8, 8) |> then(fn <<v::float-native-64>> -> v end)

  defp read(binary, index, {:s, 8}),
    do: binary |> binary_part(index, 1) |> then(fn <<v::signed-8>> -> v end)

  defp read(binary, index, {:u, 8}),
    do: binary |> binary_part(index, 1) |> then(fn <<v::unsigned-8>> -> v end)

  defp read(binary, index, {:s, 32}),
    do: binary |> binary_part(index * 4, 4) |> then(fn <<v::signed-native-32>> -> v end)

  defp read(binary, index, {:s, 64}),
    do: binary |> binary_part(index * 8, 8) |> then(fn <<v::signed-native-64>> -> v end)

  defp read(_binary, _index, type),
    do: raise(ArgumentError, "reading #{inspect(type)} elements isn't supported")
end
