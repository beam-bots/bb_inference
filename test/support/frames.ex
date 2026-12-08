# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Test.Frames do
  @moduledoc """
  I420 frames built from RGB, with BT.601 limited-range coefficients - the
  inverse of what `BB.Inference.Image.Nx` applies.
  """

  @doc """
  A frame `width` x `height` (both even) whose pixel at `{x, y}` is
  `colour_at.(x, y)`, an `{r, g, b}` tuple. Each 2x2 block takes the chroma
  of its top-left pixel, so blocks should be one colour.
  """
  @spec frame(pos_integer(), pos_integer(), (non_neg_integer(), non_neg_integer() ->
                                               {0..255, 0..255, 0..255})) :: map()
  def frame(width, height, colour_at) do
    luma =
      for y <- 0..(height - 1), x <- 0..(width - 1), into: <<>>, do: <<y_of(colour_at.(x, y))>>

    blocks = for y <- 0..(height - 1)//2, x <- 0..(width - 1)//2, do: colour_at.(x, y)

    u = for colour <- blocks, into: <<>>, do: <<u_of(colour)>>
    v = for colour <- blocks, into: <<>>, do: <<v_of(colour)>>

    %{format: {:raw, :I420}, width: width, height: height, data: luma <> u <> v}
  end

  @doc "A frame of one colour."
  @spec solid(pos_integer(), pos_integer(), {0..255, 0..255, 0..255}) :: map()
  def solid(width, height, colour), do: frame(width, height, fn _x, _y -> colour end)

  defp y_of({r, g, b}), do: clamp(16 + 0.257 * r + 0.504 * g + 0.098 * b)
  defp u_of({r, g, b}), do: clamp(128 - 0.148 * r - 0.291 * g + 0.439 * b)
  defp v_of({r, g, b}), do: clamp(128 + 0.439 * r - 0.368 * g - 0.071 * b)

  defp clamp(value), do: value |> round() |> max(0) |> min(255)
end
