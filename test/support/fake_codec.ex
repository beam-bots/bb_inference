# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Test.FakeCodec do
  @moduledoc """
  A `:doubling` codec: encodes a list of numbers as input `"x"`, and decodes
  output `"y"` back into a list, offset by `:offset`.
  """

  @behaviour BB.Inference.ModelCodec

  alias BB.Inference.Description

  @impl true
  def task, do: :doubling

  @impl true
  def options_schema do
    Spark.Options.new!(offset: [type: :integer, default: 0, doc: "Added to every result"])
  end

  @impl true
  def fit(%Description{outputs: [%{name: "y"}]}, opts), do: {:ok, %{offset: opts[:offset]}}
  def fit(_description, _opts), do: {:error, "one output named \"y\""}

  @impl true
  def encode(values, _state), do: {:ok, %{"x" => Nx.tensor([values], type: :f32)}, length(values)}

  @impl true
  def decode(%{"y" => y}, count, state) do
    {:ok, y |> Nx.to_flat_list() |> Enum.take(count) |> Enum.map(&(&1 + state.offset))}
  end
end

defmodule BB.Inference.Test.OtherTaskCodec do
  @moduledoc "A codec for a task no test component asks for."

  @behaviour BB.Inference.ModelCodec

  @impl true
  def task, do: :pose_estimation

  @impl true
  def options_schema, do: []

  @impl true
  def fit(_description, _opts), do: {:ok, nil}

  @impl true
  def encode(_input, _state), do: {:error, :unused}

  @impl true
  def decode(_outputs, _context, _state), do: {:error, :unused}
end
