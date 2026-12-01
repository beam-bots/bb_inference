# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.QuantisationTest do
  use ExUnit.Case, async: true

  alias BB.Inference.Quantisation

  test "an unquantised value is read as it is" do
    binary = Nx.to_binary(Nx.tensor([1.5, -2.25], type: :f32))
    assert Quantisation.value(binary, 1, {:f, 32}, nil) == -2.25
  end

  test "a per-tensor quantised value is dequantised" do
    binary = <<0, 128, 255>>
    quantisation = %Quantisation{scale: 0.5, zero_point: 128}

    assert Enum.map(0..2, &Quantisation.value(binary, &1, {:u, 8}, quantisation)) ==
             [-64.0, 0.0, 63.5]
  end

  test "a signed quantised value is dequantised" do
    quantisation = %Quantisation{scale: 0.25, zero_point: -1}
    assert Quantisation.value(<<-5::signed-8>>, 0, {:s, 8}, quantisation) == -1.0
  end

  test "a per-axis quantised value uses its channel's scale and zero point" do
    # Shape {2, 3}, quantised along axis 1: each column has its own scale.
    binary = <<10, 10, 10, 20, 20, 20>>
    quantisation = %Quantisation{scale: [1.0, 2.0, 3.0], zero_point: [0, 10, 0], axis: 1}

    values = Enum.map(0..5, &Quantisation.value(binary, &1, {:u, 8}, quantisation, {2, 3}))
    assert values == [10.0, 0.0, 30.0, 20.0, 20.0, 60.0]
  end

  test "affine/1 gives the step that quantises a real value" do
    assert Quantisation.affine(nil) == {1.0, 0.0}
    assert Quantisation.affine(%Quantisation{scale: 0.5, zero_point: 3}) == {2.0, 3.0}
  end

  test "reading an unsupported type says so" do
    assert_raise ArgumentError, ~r/\{:f, 16\}/, fn ->
      Quantisation.value(<<0, 0>>, 0, {:f, 16}, nil)
    end
  end
end
