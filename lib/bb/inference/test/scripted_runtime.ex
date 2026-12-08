# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Test.ScriptedRuntime do
  @moduledoc """
  A runtime for testing codecs and the components that use them, with no
  model file: it describes the input and outputs it is given as options, and
  answers every run with the same output values. It prepares images with
  `BB.Inference.Image.Nx`.

      model :detector do
        runtime {BB.Inference.Test.ScriptedRuntime,
                 input: %Tensor{name: "image", shape: {1, 32, 32, 3}, type: {:u, 8}},
                 outputs: [{%Tensor{name: "rows", shape: {1, 1, 6}, type: {:f, 32}}, values}]}

        source "test/fixtures/model.bin"
        codec MyCodec
      end

  Options:

  - `:input` - the input `BB.Inference.Description.Tensor`
  - `:outputs` - `{tensor, values}` pairs, `values` being a flat list

  To see what each run was given, store a pid at
  `{BB.Inference.Test.ScriptedRuntime, :recipient}` in `:persistent_term`;
  each run's inputs are sent to it as `{:scripted_runtime, :run, inputs}`.
  """

  @behaviour BB.Inference.Runtime

  alias BB.Inference.Description

  @impl BB.Inference.Runtime
  def load(_path, opts), do: {:ok, opts}

  @impl BB.Inference.Runtime
  def describe(opts) do
    %Description{
      inputs: [Keyword.fetch!(opts, :input)],
      outputs: opts |> Keyword.fetch!(:outputs) |> Enum.map(&elem(&1, 0))
    }
  end

  @impl BB.Inference.Runtime
  def run(opts, inputs) do
    case :persistent_term.get({__MODULE__, :recipient}, nil) do
      nil -> :ok
      pid -> send(pid, {:scripted_runtime, :run, inputs})
    end

    {:ok,
     opts
     |> Keyword.fetch!(:outputs)
     |> Map.new(fn {tensor, values} ->
       {tensor.name, values |> Nx.tensor(type: tensor.type) |> Nx.reshape(tensor.shape)}
     end)}
  end

  @impl BB.Inference.Runtime
  def can?(_capability), do: false

  @impl BB.Inference.Runtime
  defdelegate prepare_image(frame, spec), to: BB.Inference.Image.Nx, as: :prepare
end
