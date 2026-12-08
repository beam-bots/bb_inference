# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.ImageTest do
  use ExUnit.Case, async: true

  alias BB.Inference.Description
  alias BB.Inference.Description.Tensor
  alias BB.Inference.Image
  alias BB.Inference.Image.{Spec, Transform}
  alias BB.Inference.Quantisation
  alias BB.Inference.Test.{FakeRuntime, Frames, ScriptedRuntime}

  @red {255, 0, 0}
  @blue {0, 0, 255}

  describe "spec/3" do
    test "reads the layout and size from an NHWC input" do
      assert {:ok, %Spec{layout: :nhwc, width: 32, height: 24, runtime: ScriptedRuntime}} =
               spec(%Tensor{name: "image", shape: {1, 24, 32, 3}, type: {:u, 8}})
    end

    test "reads the layout and size from an NCHW input" do
      assert {:ok, %Spec{layout: :nchw, width: 32, height: 24}} =
               spec(%Tensor{name: "image", shape: {1, 3, 24, 32}, type: {:f, 32}})
    end

    test "folds mean and standard deviation into one affine step per channel" do
      {:ok, spec} =
        spec(%Tensor{name: "image", shape: {1, 8, 8, 3}, type: {:f, 32}},
          mean: {10.0, 20.0, 30.0},
          std: 2.0
        )

      assert spec.alpha == {0.5, 0.5, 0.5}
      assert spec.beta == {-5.0, -10.0, -15.0}
    end

    test "folds per-tensor input quantisation in as well" do
      quantisation = %Quantisation{scale: 1 / 128, zero_point: 128}

      {:ok, spec} =
        spec(
          %Tensor{name: "image", shape: {1, 8, 8, 3}, type: {:u, 8}, quantisation: quantisation},
          mean: 127.5,
          std: 127.5
        )

      # SSD MobileNet's quantised input: -1..1 at a scale of 1/128 lands back
      # on (very nearly) raw pixels.
      {alpha, _, _} = spec.alpha
      {beta, _, _} = spec.beta
      assert_in_delta 0 * alpha + beta, 0.0, 1.0e-9
      assert_in_delta 255 * alpha + beta, 256.0, 1.0e-9
    end

    test "rejects per-axis input quantisation" do
      quantisation = %Quantisation{scale: [1.0, 1.0, 1.0], zero_point: [0, 0, 0], axis: 3}

      assert {:error, "an image input quantised per tensor, not per axis"} =
               spec(%Tensor{
                 name: "image",
                 shape: {1, 8, 8, 3},
                 type: {:u, 8},
                 quantisation: quantisation
               })
    end

    test "rejects an input that isn't a fixed-size image" do
      assert {:error, "an image input of {1, 3, height, width}" <> _} =
               spec(%Tensor{name: "image", shape: {1, nil, nil, 3}, type: {:u, 8}})
    end

    test "rejects an element type it can't produce" do
      assert {:error, "an image input of type u8, s8 or f32, not {:f, 16}"} =
               spec(%Tensor{name: "image", shape: {1, 8, 8, 3}, type: {:f, 16}})
    end

    test "rejects a runtime that can't prepare images" do
      description = %Description{runtime: FakeRuntime}
      tensor = %Tensor{name: "image", shape: {1, 8, 8, 3}, type: {:u, 8}}

      assert {:error, message} = Image.spec(description, tensor, opts([]))
      assert message =~ "BB.Inference.Test.FakeRuntime can't"
    end
  end

  describe "layout_frame/3" do
    test "stretches to fill" do
      {:ok, spec} = spec(%Tensor{name: "image", shape: {1, 32, 32, 3}, type: {:u, 8}})

      assert {%Transform{scale_x: 2.0, scale_y: 1.5, offset_x: 0, offset_y: 0}, {32, 32}, {0, 0}} =
               Image.layout_frame(64, 48, spec)
    end

    test "letterboxes in the top-left corner" do
      {:ok, spec} =
        spec(%Tensor{name: "image", shape: {1, 32, 32, 3}, type: {:u, 8}}, resize: :letterbox)

      assert {%Transform{scale_x: 2.0, scale_y: 2.0, offset_x: 0, offset_y: 0}, {32, 16}, {0, 0}} =
               Image.layout_frame(64, 32, spec)
    end

    test "letterboxes in the centre" do
      {:ok, spec} =
        spec(%Tensor{name: "image", shape: {1, 32, 32, 3}, type: {:u, 8}},
          resize: :letterbox,
          letterbox_align: :centre
        )

      assert {%Transform{offset_x: 0, offset_y: 8}, {32, 16}, {0, 8}} =
               Image.layout_frame(64, 32, spec)
    end
  end

  describe "to_frame/2" do
    test "maps a box back to frame pixels, clipped to the frame" do
      transform = %Transform{
        scale_x: 2.0,
        scale_y: 2.0,
        offset_x: 0,
        offset_y: 8,
        width: 64,
        height: 32
      }

      assert Image.to_frame({4, 4, 40, 20}, transform) == {8.0, 0.0, 64.0, 24.0}
    end
  end

  describe "prepare/2, in Nx" do
    test "converts I420 to RGB, stretched to the input" do
      {:ok, spec} = spec(%Tensor{name: "image", shape: {1, 16, 16, 3}, type: {:u, 8}})

      assert {:ok, tensor, %Transform{scale_x: 2.0}} =
               Image.prepare(Frames.solid(32, 24, @red), spec)

      assert Nx.shape(tensor) == {1, 16, 16, 3}
      assert Nx.type(tensor) == {:u, 8}
      assert_colour(tensor[[0, 8, 8]], @red)
    end

    test "gives BGR when the model takes it" do
      {:ok, spec} =
        spec(%Tensor{name: "image", shape: {1, 16, 16, 3}, type: {:u, 8}}, colour: :bgr)

      {:ok, tensor, _transform} = Image.prepare(Frames.solid(32, 24, @red), spec)

      assert_colour(tensor[[0, 8, 8]], {0, 0, 255})
    end

    test "keeps left on the left and top at the top" do
      {:ok, spec} = spec(%Tensor{name: "image", shape: {1, 16, 16, 3}, type: {:u, 8}})
      frame = Frames.frame(32, 32, fn x, y -> if x < 16 and y < 16, do: @red, else: @blue end)

      {:ok, tensor, _transform} = Image.prepare(frame, spec)

      assert_colour(tensor[[0, 2, 2]], @red)
      assert_colour(tensor[[0, 2, 13]], @blue)
      assert_colour(tensor[[0, 13, 2]], @blue)
    end

    test "lays out NCHW, one plane per channel" do
      {:ok, spec} = spec(%Tensor{name: "image", shape: {1, 3, 16, 16}, type: {:u, 8}})

      {:ok, tensor, _transform} = Image.prepare(Frames.solid(32, 24, @red), spec)

      assert Nx.shape(tensor) == {1, 3, 16, 16}
      assert_colour(tensor[[0, .., 8, 8]], @red)
    end

    test "letterboxes, padding with grey" do
      {:ok, spec} =
        spec(%Tensor{name: "image", shape: {1, 16, 16, 3}, type: {:u, 8}},
          resize: :letterbox,
          letterbox_align: :centre,
          pad: 114
        )

      {:ok, tensor, %Transform{offset_y: 4}} = Image.prepare(Frames.solid(32, 16, @red), spec)

      assert Nx.to_flat_list(tensor[[0, 1, 8]]) == [114, 114, 114]
      assert_colour(tensor[[0, 8, 8]], @red)
      assert Nx.to_flat_list(tensor[[0, 14, 8]]) == [114, 114, 114]
    end

    test "normalises into floats" do
      {:ok, spec} =
        spec(%Tensor{name: "image", shape: {1, 8, 8, 3}, type: {:f, 32}}, mean: 127.5, std: 127.5)

      {:ok, tensor, _transform} = Image.prepare(Frames.solid(16, 16, @red), spec)

      [r, g, b] = Nx.to_flat_list(tensor[[0, 4, 4]])
      assert_in_delta r, 1.0, 0.03
      assert_in_delta g, -1.0, 0.03
      assert_in_delta b, -1.0, 0.03
    end

    test "quantises, saturating at the type's limits" do
      # raw = pixel * 2 - 200, so full red overflows s8 and none underflows.
      quantisation = %Quantisation{scale: 0.5, zero_point: -200}

      {:ok, spec} =
        spec(%Tensor{
          name: "image",
          shape: {1, 8, 8, 3},
          type: {:s, 8},
          quantisation: quantisation
        })

      {:ok, tensor, _transform} = Image.prepare(Frames.solid(16, 16, @red), spec)

      assert Nx.type(tensor) == {:s, 8}
      assert [127, -128, -128] = Nx.to_flat_list(tensor[[0, 4, 4]])
    end

    test "refuses a frame that isn't raw I420" do
      {:ok, spec} = spec(%Tensor{name: "image", shape: {1, 8, 8, 3}, type: {:u, 8}})
      frame = %{format: {:raw, :RGB}, width: 8, height: 8, data: <<>>}

      assert {:error, {:unsupported_format, {:raw, :RGB}}} = Image.prepare(frame, spec)
    end
  end

  defp spec(tensor, opts \\ []) do
    Image.spec(%Description{runtime: ScriptedRuntime}, tensor, opts(opts))
  end

  defp opts(opts) do
    schema = Spark.Options.new!(Image.options_schema())
    Spark.Options.validate!(opts, schema)
  end

  # BT.601 to I420 and back loses a little.
  defp assert_colour(pixel, {r, g, b}) do
    [pr, pg, pb] = Nx.to_flat_list(pixel)
    assert_in_delta pr, r, 3
    assert_in_delta pg, g, 3
    assert_in_delta pb, b, 3
  end
end
