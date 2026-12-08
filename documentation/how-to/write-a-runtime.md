<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# Write a runtime

Implement `BB.Inference.Runtime` to run models on a new inference library or
accelerator. This guide assumes you have an Elixir binding for the library
that can load a model file and run it on binaries. For why the contract is
shaped the way it is, read
[Runtimes, codecs and tasks](../topics/runtimes-codecs-and-tasks.md).

Two runtimes ship, and are the worked examples to read alongside this guide:

- [`bb_inference_opencv`](https://github.com/beam-bots/bb_inference_opencv)
  (`BB.Inference.OpenCV`) runs ONNX through OpenCV's DNN module. It shows a
  runtime with a limited `describe/1` and an accelerator it can't confirm.
- [`bb_inference_tflite`](https://github.com/beam-bots/bb_inference_tflite)
  (`BB.Inference.TFLite`) runs TensorFlow Lite. It shows quantised tensors
  passed through raw, and an interpreter owned by one process.

## Set up the package

A runtime lives in its own package, so that a robot only pulls in the
libraries for the runtimes it uses. Create a package that depends on `bb`
and `bb_inference`:

```elixir
{:bb, "~> 0.34"},
{:bb_inference, "~> 0.1"},
```

For a package maintained in the Beam Bots organisation, follow the
[new-package guide](https://github.com/beam-bots/bb_workspace/blob/main/documentation/new-package.md)
instead, which uses `bb_dep/2` so the workspace can build against local
checkouts.

Name the module `BB.Inference.<Library>`.

## Know who calls you

Every callback is called from one process: the model's own
`BB.Inference.ModelController`. It calls `load/2` once, then `describe/1`
once, then `run/2` for each inference, and `unload/1` when it stops. Calls
to `run/2` are serialised by that process.

So a binding whose handles belong to the process that created them works
without extra effort; the TFLite interpreter is one.

Each model has its own process and handle. If your library shares state
across models, such as a device context, your runtime package must
coordinate access to that state.

## Implement `load/2`

`load/2` gets the path of the artefact the build placed, and the options
given on the model's `runtime`. Return `{:ok, handle}` or `{:error, reason}`.
The handle is yours: the controller stores it and passes it back to every
other callback.

```elixir
defmodule BB.Inference.MyAccel do
  @behaviour BB.Inference.Runtime

  alias BB.Inference.Description
  alias BB.Inference.Description.Tensor

  @impl true
  def load(path, opts) do
    with {:ok, model} <- MyAccel.Binding.load(path, device: Keyword.get(opts, :device, 0)) do
      {:ok, %{model: model, description: describe_model(model)}}
    else
      {:error, reason} -> {:error, {:my_accel, reason}}
    end
  end
```

Return errors; don't raise. An `{:error, reason}` becomes a
`BB.Error.Invalid.Inference.LoadFailed` carrying `reason`, and is reported
and logged on one line.

If `load/2` fails after acquiring something, release it before returning the
error. The controller only calls `unload/1` for a handle it was given.

Options aren't validated for you. The `runtime` option takes a module or a
`{module, keyword}` tuple and nothing checks the keyword list against a
schema, so document your options in the module's docs and give each a
default.

## Implement `describe/1`

Return a `BB.Inference.Description`: the model's inputs and outputs, in the
order the model declares them, each as a `BB.Inference.Description.Tensor`.

```elixir
  @impl true
  def describe(%{description: description}), do: description

  defp describe_model(model) do
    %Description{
      inputs: Enum.map(MyAccel.Binding.inputs(model), &tensor/1),
      outputs: Enum.map(MyAccel.Binding.outputs(model), &tensor/1)
    }
  end

  defp tensor(info) do
    %Tensor{name: info.name, shape: info.shape, type: info.type}
  end
```

Report what the library tells you and nothing more:

- **`name`** — the key `run/2` uses for this tensor.
- **`shape`** — a tuple, with `nil` for any dimension the model leaves
  dynamic. `nil` for the whole shape if you can't find it.
- **`type`** — the `Nx.Type` of the values `run/2` takes or gives. For a
  quantised tensor that is the raw integer type, such as `{:u, 8}`.
- **`layout`** — `:nchw`, `:nhwc` or similar, only if the format records it.
  Neither shipped runtime can, and both leave it `nil`.
- **`quantisation`** — a `BB.Inference.Quantisation` with the tensor's scale
  and zero point, if it is quantised and the library tells you. Per-axis
  quantisation sets `axis` and gives lists of scales and zero points.

A partial description is fine. A guessed one isn't: a codec that sees a
`nil` refuses to fit, and the model fails to load with a message saying so,
but a codec that sees a wrong value fits and produces nonsense.

Work the description out in `load/2` and keep it in the handle, as both
shipped runtimes do, so that `describe/1` can't fail.

## Implement `run/2`

`run/2` gets a map of input names to `Nx` tensors and returns a map of
output names to tensors, in the model's own types.

```elixir
  @impl true
  def run(%{model: model, description: description}, inputs) do
    with {:ok, binaries} <- input_binaries(description.inputs, inputs),
         {:ok, results} <- MyAccel.Binding.run(model, binaries) do
      {:ok,
       description.outputs
       |> Enum.zip(results)
       |> Map.new(fn {output, binary} ->
         {output.name, binary |> Nx.from_binary(output.type) |> Nx.reshape(output.shape)}
       end)}
    else
      {:error, reason} -> {:error, {:my_accel, reason}}
    end
  end

  defp input_binaries(declared, inputs) do
    Enum.reduce_while(declared, {:ok, []}, fn tensor, {:ok, binaries} ->
      case Map.fetch(inputs, tensor.name) do
        {:ok, value} -> {:cont, {:ok, binaries ++ [Nx.to_binary(value)]}}
        :error -> {:halt, {:error, {:missing_input, tensor.name}}}
      end
    end)
  end
```

- **Pass raw values.** `run/2` never quantises an input or dequantises an
  output, even when it would be convenient. Image inputs arrive already
  quantised by `prepare_image/2`, and codecs dequantise outputs where it is
  cheap; see `BB.Inference.Quantisation`.
- **Refuse what doesn't match.** A missing input, or an input of the wrong
  type, is an `{:error, reason}`. `BB.Inference.TFLite` returns
  `{:error, {:wrong_type, name, expected: type, got: type}}` rather than
  reinterpreting the bytes.
- **Return tensors on `Nx.BinaryBackend`.** Codecs read outputs with
  `Nx.to_binary/1` or `BB.Inference.Quantisation.value/5` and shouldn't need
  your library to do it. `BB.Inference.OpenCV` moves its outputs off
  `Evision.Backend` for this reason.

A raise in `run/2` is rescued by the controller and returned to the caller
as `{:error, exception}`, so the model keeps running. Return errors anyway —
an exception's message is the only description the caller then gets.

## Implement `prepare_image/2`

Image codecs hand frame preparation to the model's runtime, through
`BB.Inference.Image.prepare/2`, so that each runtime can use the image tools
that suit it. A runtime that leaves `prepare_image/2` undefined can still run
models, but no image codec will fit it.

If your library has no image tools of its own, delegate to the Nx
implementation:

```elixir
@impl BB.Inference.Runtime
defdelegate prepare_image(frame, spec), to: BB.Inference.Image.Nx, as: :prepare
```

If it has its own, convert the `{:raw, :I420}` frame to the
`BB.Inference.Image.Spec`: colour order, resize, the per-channel affine step
`raw = pixel * alpha + beta` (which already includes any quantisation),
rounding and saturation to `spec.type`, and `spec.layout`. Take the resized
size, the padding and the transform from `BB.Inference.Image.layout_frame/3`
rather than working them out yourself, so every runtime puts the image in
the same place. `BB.Inference.OpenCV` does all of it in OpenCV.

`prepare_image/2` runs in the component's process, not the model's, and
takes no handle, so it must not depend on the loaded model.

## Implement `can?/1`

`can?/1` says what the runtime supports. Answer `true` only for what you can
stand behind, and `false` for anything else, including capabilities you
don't recognise:

```elixir
  @impl true
  def can?(:describe_names), do: true
  def can?(:describe_shapes), do: true
  def can?(:describe_types), do: true
  def can?({:format, :my_format}), do: true
  def can?(_capability), do: false
```

The capabilities in use are listed in `BB.Inference.Runtime`.

### Be honest about accelerators

`{:accelerator, accelerator}` means the runtime can confirm the model is
running on that accelerator — not that it asked for it. Many libraries fall
back to the CPU silently when a delegate or backend isn't available:
OpenCV does, so `BB.Inference.OpenCV` answers `false` for every accelerator
even when given a CUDA backend. If your library can't tell you where the
model ended up, answer `false`.

## Implement `unload/1`, if you can

Define `unload/1` if the library can free a model's resources on demand. The
controller traps exits, so it is called when the controller's supervisor
shuts it down as well as when the model stops on its own, and when the
codec doesn't fit after a successful load.

```elixir
  @impl true
  def unload(%{model: model}) do
    MyAccel.Binding.free(model)
    :ok
  end

  def can?(:unload), do: true
```

Put `can?(:unload)` with your other `can?/1` clauses. Leave `unload/1`
undefined if resources are only freed when the handle is garbage collected,
as with both shipped runtimes. Like `describe/1`, it runs with the handle in
the process's state, so it shouldn't raise.

## Test it with a tiny model

Test the runtime directly, without a robot: write a model small enough to
reason about, load it, and check `describe/1` and `run/2`.

```elixir
defmodule BB.Inference.MyAccelTest do
  use ExUnit.Case, async: true

  alias BB.Inference.Description
  alias BB.Inference.Description.Tensor
  alias BB.Inference.MyAccel

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    {:ok, handle} = MyAccel.load(TinyModel.write!(Path.join(tmp_dir, "tiny.bin")), [])
    %{handle: handle}
  end

  test "describes the model in its own order", %{handle: handle} do
    assert %Description{
             inputs: [%Tensor{name: "x", shape: {1, 3}, type: {:f, 32}}],
             outputs: [%Tensor{name: "doubled"}, %Tensor{name: "squared"}]
           } = MyAccel.describe(handle)
  end

  test "runs, returning every output by name", %{handle: handle} do
    assert {:ok, %{"doubled" => doubled, "squared" => squared}} =
             MyAccel.run(handle, %{"x" => Nx.tensor([[1.0, 2.0, 3.0]])})

    assert Nx.to_flat_list(doubled) == [2.0, 4.0, 6.0]
    assert Nx.to_flat_list(squared) == [1.0, 4.0, 9.0]
  end

  test "refuses a missing input", %{handle: handle} do
    assert {:error, _reason} = MyAccel.run(handle, %{})
  end
end
```

Two outputs of the same shape and type, as here, check that you report
outputs in the model's order rather than whatever order the library hands
back. Both shipped runtimes build their test models in the test itself, so
the tests need no downloads; see `BB.Inference.OpenCV.TinyOnnx` and
`BB.Inference.TFLite.TinyTFLite`.

Also test loading a corrupt or empty file. Some libraries, OpenCV among
them, return an empty model instead of an error.

If you have quantised support, add a quantised tiny model and check that
`describe/1` reports its scale and zero point and that `run/2` returns raw
values.

## Use it

```elixir
model :detector do
  runtime {BB.Inference.MyAccel, device: 1}
  source "models/detector.bin"
  codec BB.Estimator.ObjectDetection.FinalDetections
end
```
