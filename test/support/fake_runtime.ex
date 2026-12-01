# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Test.FakeRuntime do
  @moduledoc """
  A runtime that loads nothing and doubles every input it runs.

  With the `:gate` option, each `load/2` waits for the test to decide how it
  ends: it sends `{:fake_runtime, :load, gate, loader_pid}` to the pid stored
  at `{BB.Inference.Test.FakeRuntime, gate}` in `:persistent_term`, and waits
  for `{:fake_runtime, :load_result, result}`. With no pid stored, it loads.

  `:outputs` replaces the output the description reports, for testing codecs
  that don't fit. Each `unload/1` is reported as
  `{:fake_runtime, :unload, gate}`.
  """

  @behaviour BB.Inference.Runtime

  alias BB.Inference.Description
  alias BB.Inference.Description.Tensor

  @doc "Make every load through `gate` wait for the calling process to answer."
  @spec hold(atom()) :: :ok
  def hold(gate), do: :persistent_term.put({__MODULE__, gate}, self())

  @doc "Let loads through `gate` proceed without asking."
  @spec release(atom()) :: :ok
  def release(gate) do
    :persistent_term.erase({__MODULE__, gate})
    :ok
  end

  @doc "Answer a waiting load."
  @spec answer(pid(), :ok | {:error, term()}) :: :ok
  def answer(loader, result) do
    send(loader, {:fake_runtime, :load_result, result})
    :ok
  end

  @impl true
  def load(path, opts) do
    gate = Keyword.get(opts, :gate)

    result =
      case :persistent_term.get({__MODULE__, gate}, nil) do
        nil ->
          :ok

        recipient ->
          send(recipient, {:fake_runtime, :load, gate, self()})

          receive do
            {:fake_runtime, :load_result, result} -> result
          end
      end

    case result do
      :ok -> {:ok, %{path: path, opts: opts}}
      {:error, _reason} = error -> error
    end
  end

  @impl true
  def describe(%{opts: opts}) do
    %Description{
      inputs: [%Tensor{name: "x", shape: {nil, 3}, type: {:f, 32}}],
      outputs: Keyword.get(opts, :outputs, [%Tensor{name: "y", shape: {nil, 3}, type: {:f, 32}}])
    }
  end

  @impl true
  def run(_handle, %{"x" => x}), do: {:ok, %{"y" => Nx.multiply(x, 2)}}

  def run(_handle, inputs),
    do: raise(ArgumentError, "unexpected inputs #{inspect(Map.keys(inputs))}")

  @impl true
  def can?(_capability), do: false

  @impl true
  def unload(%{opts: opts}) do
    case :persistent_term.get({__MODULE__, :unloads}, nil) do
      nil -> :ok
      recipient -> send(recipient, {:fake_runtime, :unload, Keyword.get(opts, :gate)})
    end

    :ok
  end
end
