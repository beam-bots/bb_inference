# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.DescriptionTest do
  use ExUnit.Case, async: true

  alias BB.Inference.{Description, Quantisation}
  alias BB.Inference.Description.Tensor

  test "summary/1 names every tensor, marking unknowns and quantisation" do
    description = %Description{
      inputs: [%Tensor{name: "images", shape: {1, 3, 416, 416}, type: {:f, 32}}],
      outputs: [
        %Tensor{
          name: "boxes",
          shape: {1, nil, 4},
          type: {:u, 8},
          quantisation: %Quantisation{scale: 0.1, zero_point: 0}
        },
        %Tensor{name: "count", shape: nil, type: nil}
      ]
    }

    assert Description.summary(description) ==
             "inputs images {1, 3, 416, 416} f32; " <>
               "outputs boxes {1, ?, 4} u8 quantised, count (shape unknown) (type unknown)"
  end

  test "summary/1 says when there are no tensors" do
    assert Description.summary(%Description{}) == "inputs (none); outputs (none)"
  end
end
