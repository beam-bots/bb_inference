<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# Runtimes, codecs and tasks

A model is built from two contracts. A **runtime**
(`BB.Inference.Runtime`) loads an artefact and executes it: tensors in,
tensors out. A **codec** (`BB.Inference.ModelCodec`) turns whatever a
component has — a camera frame, say — into the tensors that one artefact
expects, and turns the artefact's outputs back into something a component
can use, such as a list of detections. The codec also names the **task** the
model performs.

```elixir
model :detector do
  runtime BB.Inference.OpenCV
  source "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.onnx"
  sha256 "c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d"
  codec BB.Estimator.Yolo.YoloX
  labels BB.Estimator.ObjectDetection.Labels.coco80()
end
```

This page explains where the line between them falls, and why.

## The codec belongs to the model

Different exports of the same model can expect different input formats, so
the codec and its options belong beside the model file in the declaration.

Megvii's own YOLOX ONNX export takes BGR pixels from 0 to 255, letterboxed.
A TensorFlow Lite conversion of the same network takes RGB, normalised with
ImageNet's per-channel mean and standard deviation. Both are "YOLOX"; feed
either one the other's input and it runs without complaint and detects
nothing useful.

So the codec is declared on the `model`, beside the artefact it describes,
and its options carry the conventions:

```elixir
model :detector do
  runtime BB.Inference.TFLite
  source "models/yolox_nano.tflite"
  codec {BB.Estimator.Yolo.YoloX,
         colour: :rgb, mean: {123.675, 116.28, 103.53}, std: {58.395, 57.12, 57.375}}
end
```

Swapping one artefact for another is then a change in one place. Every
component that names `:detector` carries on unchanged.

The codec's options are validated against its `options_schema/0` when the
robot compiles, and the model carries them forward with the codec's defaults
applied. A misspelt option fails the build rather than the first frame.

## The codec is fitted once

A codec can only know whether it fits an artefact once the artefact is
loaded and the runtime has described it. When the model loads, its process
calls the codec's `fit/2` with the runtime's `BB.Inference.Description`. The
codec checks the inputs and outputs are what it needs and prepares whatever
it will use for every inference — which output holds the boxes, the input
size to letterbox to.

A codec that doesn't fit is a load failure, reported as a
`BB.Error.Invalid.Inference.CodecMismatch` that gives the codec's own account
of what it expected next to a summary of what the runtime found. It is
handled like any other load failure; see
[How a model runs](how-a-model-runs.md).

After that, encoding and decoding run in the component's process, through
`BB.Inference.infer/4`, using the fitted state from
`BB.Inference.loaded_model/2`.

## There is no `task` on the model

A component names a model through an option typed
`BB.Inference.model_ref(task)`:

```elixir
use BB.Estimator,
  options_schema: [
    model: [type: BB.Inference.model_ref(:object_detection), required: true]
  ]
```

The task is how the component and the codec agree: what `encode/2` accepts
and what `decode/3` returns are defined by whoever defines the task.
`bb_estimator_object_detection` defines `:object_detection`.

The task is the codec's `task/0`, not an attribute on the model. A model
whose codec is `BB.Estimator.Yolo.YoloX` performs `:object_detection`
because that is what that codec converts to and from. A separate `task` on
the model could only repeat it or contradict it.

## Model references are checked when the robot compiles

`model_ref/1` on its own only checks that the option is an atom — option
validation sees a value, not the robot. The full check happens in a
transformer once the whole robot is known: every option typed with
`model_ref/1`, on any component of the robot, must name
a model the robot declares, and that model's codec must perform the task the
option asks for. Either mistake fails the build with an error at the
component's path naming the model and what was wrong.

This is a transformer rather than a Spark verifier on purpose. Spark reports
verifier errors as warnings and compiles the module anyway, which would turn
a wrong model name into a robot that builds and then fails when the
component starts.

## Runtimes pass raw values

A quantised model's tensors hold small integers that stand for real values:
`real = (raw - zero_point) * scale`. Converting between the two happens where
it is cheap, never as a separate pass over a whole tensor.

On the input side, an image's quantisation folds into the normalisation it
needs anyway: `(pixel - mean) / std / scale + zero_point` is one affine step
per channel, applied as the image is converted to the tensor's type. On the
output side, a detector's output tensor holds thousands of candidates of
which a codec reads a handful; dequantising only those is nearly free, where
converting the whole tensor on Nx's binary backend costs tens to hundreds of
milliseconds a frame.

So `run/2` never quantises or dequantises. It takes and returns each tensor
in the model's own type, `describe/1` reports each tensor's scale and zero
point as a `BB.Inference.Quantisation`, image inputs are quantised as they
are prepared, and codecs read output values with
`BB.Inference.Quantisation.value/5`.

## Runtimes prepare images

What a codec knows about an image input is the artefact's convention:
colour order, resize, mean and standard deviation. How to carry it out is a
question of tools, and the right tools depend on where the model runs. A
runtime on a CPU might use OpenCV; one on an accelerator might resize on the
device; one built on Nx can use Nx on whatever backend the application
configures.

So a codec describes the preparation, as a `BB.Inference.Image.Spec` built
in `fit/2`, and the model's runtime carries it out through its
`prepare_image/2`. The model's process records the runtime on the
`BB.Inference.Description` it fits the codec with, which is how the spec
knows whom to ask. `BB.Inference.OpenCV` prepares images in OpenCV;
`BB.Inference.TFLite` uses `BB.Inference.Image.Nx`. Every runtime takes its
resize and padding from `BB.Inference.Image.layout_frame/3`, so a model's
boxes land in the same place whichever runtime ran it.

## `describe/1` is partial

What a runtime can find out about a loaded artefact depends on the runtime,
not on the artefact. `BB.Inference.Description` therefore has a slot for
everything a codec might want to check, and the rule is that a runtime
reports what it can and leaves the rest `nil`, rather than guessing. A
dimension the model leaves dynamic is `nil` inside the shape.

Inputs and outputs are lists, in the order the model declares them, not maps
by name. Two outputs can share a shape and type — an SSD's classes and scores
are both `{1, N}` floats — and their position is then the only thing that
tells them apart.

The two runtimes the ecosystem ships report:

| | `BB.Inference.OpenCV` | `BB.Inference.TFLite` |
|---|---|---|
| Names | yes | yes |
| Shapes | yes | yes |
| Types | yes | yes |
| Layout | no — ONNX has no layout annotation | no — TFLite tensors carry none |
| Quantisation | no — OpenCV hides it | yes, per-tensor and per-axis |
| Accelerator | never confirmed | never confirmed |

OpenCV has no API for a network's declared inputs, so
`BB.Inference.OpenCV` reads them from OpenCV's debugging dump of the graph.
If a future OpenCV changes that format, the description comes back with
`nil` fields and the codec refuses to fit — a load failure saying so,
rather than a model running on the wrong assumptions.

A codec should therefore check only what it needs, and treat `nil` as "the
runtime couldn't say". Layout, in particular, is never reported by either
runtime; codecs infer it from the shape.

`can?/1` answers the same questions ahead of time — `can?(:describe_quantisation)`
and so on — for code that needs to know what a runtime will report before
loading anything.

## Related

- [How a model runs](how-a-model-runs.md) covers the model's process and its
  failures.
- [Write a runtime](../how-to/write-a-runtime.md) puts the runtime contract
  to work.
- `BB.Inference.ModelCodec` documents the codec callbacks.
