<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

<img src="https://github.com/beam-bots/bb/blob/main/logos/beam_bots_logo.png?raw=true" alt="Beam Bots Logo" width="250" />

# bb_inference

[![CI](https://github.com/beam-bots/bb_inference/actions/workflows/ci.yml/badge.svg)](https://github.com/beam-bots/bb_inference/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache--2.0-green.svg)](https://opensource.org/licenses/Apache-2.0)
[![Hex version badge](https://img.shields.io/hexpm/v/bb_inference.svg)](https://hex.pm/packages/bb_inference)
[![Hexdocs badge](https://img.shields.io/badge/docs-hexdocs-purple)](https://hexdocs.pm/bb_inference)
[![REUSE status](https://api.reuse.software/badge/github.com/beam-bots/bb_inference)](https://api.reuse.software/info/github.com/beam-bots/bb_inference)
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/beam-bots/bb_inference)

Declare machine-learning models on a [Beam Bots](https://github.com/beam-bots/bb)
robot, fetch their artefacts at build time, and run them through a pluggable
runtime.

```elixir
defmodule MyRobot do
  use BB, extensions: [BB.Inference]

  inference do
    model :detector do
      runtime BB.Inference.OpenCV
      source "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.onnx"
      sha256 "c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d"
      codec BB.Estimator.Yolo.YoloX
      labels BB.Estimator.ObjectDetection.Labels.coco80()
    end
  end

  topology do
    link :head do
      sensor :camera, {BB.Camera.V4L, device: "/dev/video0"} do
        estimator :objects, {BB.Estimator.ObjectDetection, model: :detector}
      end
    end
  end
end
```

This package has no camera or OpenCV dependencies. It provides:

- **The `inference` DSL section.** A `model` declares a model file, a
  runtime to execute it, and a codec to prepare its inputs and interpret its
  outputs.
- **`BB.Inference.Runtime`**, the behaviour a runtime package implements:
  `load`, `describe`, `run`, `can?`, and optionally `unload` and
  `prepare_image`.
  [`bb_inference_opencv`](https://github.com/beam-bots/bb_inference_opencv)
  runs ONNX through OpenCV;
  [`bb_inference_tflite`](https://github.com/beam-bots/bb_inference_tflite)
  runs TensorFlow Lite.
- **`BB.Inference.ModelCodec`**, the behaviour for converting a task's input
  into a model's tensors and its output back. The codec states its task;
  [`bb_estimator_object_detection`](https://github.com/beam-bots/bb_estimator_object_detection)
  defines `:object_detection`.
- **`BB.Inference.Image`**, which image codecs use to turn a camera frame
  into a model input. The codec describes the preparation; the model's
  runtime carries it out with its own tools, or with
  `BB.Inference.Image.Nx`.
- **A controller per model.** Each `model` becomes a robot-level controller
  that loads the artefact after the robot has started and serves it to
  components.
- **A Mix compiler** that fetches every artefact into `priv` when the
  project builds, through a download cache outside the project, so models
  are part of every release.
- **A compile-time check** that each component naming a model names one
  that exists and performs the task it needs.

## Installation

```bash
mix igniter.install bb_inference
```

This adds the extension to your robot, the `:bb_inference` compiler to your
project and `priv/bb_inference/` to `.gitignore`. By hand:

```elixir
# mix.exs
def project do
  [
    compilers: Mix.compilers() ++ [:bb_inference],
    # ...
  ]
end

def deps do
  [
    {:bb_inference, "~> 0.2.1"}
  ]
end
```

## Artefacts

`source` is an `http`/`https` URL, which must declare a `sha256`, or a path
relative to the project. A model inside an archive names the file with
`archive_member`. Every build places the artefacts under `priv`, so they are
part of every release, and downloads are cached outside the project. A
failed download is a warning; a hash that doesn't match fails the build.

See [Declare a model artefact](documentation/how-to/declare-a-model-artefact.md)
and [Build offline or in CI](documentation/how-to/build-offline-or-in-ci.md).

## When a model fails to load

The model's controller reports the error through `BB.Safety.report_error/3`
and stops. Its supervisor restarts it straight away. After repeated
failures the robot enters `:error` and stops retrying. Once you have fixed
the cause, call `BB.Safety.force_disarm/1` to acknowledge the fault and try
again. In simulation a model is left out unless it is declared
`simulation :start`. See
[How a model runs](documentation/topics/how-a-model-runs.md).

## Documentation

How-to guides:

- [Declare a model artefact](documentation/how-to/declare-a-model-artefact.md)
- [Build offline or in CI](documentation/how-to/build-offline-or-in-ci.md)
- [Write a runtime](documentation/how-to/write-a-runtime.md)

Explanation:

- [How a model runs](documentation/topics/how-a-model-runs.md)
- [Runtimes, codecs and tasks](documentation/topics/runtimes-codecs-and-tasks.md)

Reference:

- [Error types](documentation/reference/error-types.md)
- [Telemetry events](documentation/reference/telemetry-events.md)
- [DSL reference](documentation/dsls/DSL-BB.Inference.md)
- [Hexdocs](https://hexdocs.pm/bb_inference)
