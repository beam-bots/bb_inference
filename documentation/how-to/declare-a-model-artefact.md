<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# Declare a model artefact

Set a model's `source` to a URL or a local file. If the model is inside an
archive, also set `archive_member`. The compiler copies the model file into
your application when you build.
This guide assumes `bb_inference` is installed, with `:bb_inference` in your
project's `compilers`; `mix igniter.install bb_inference` does both.

## From a URL

Give the URL as `source` and the file's SHA-256, hex encoded, as `sha256`:

```elixir
model :detector do
  runtime BB.Inference.OpenCV
  source "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.onnx"
  sha256 "c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d"
  codec BB.Estimator.Yolo.YoloX
end
```

`sha256` is required for a URL; a model without one fails to compile:

```
** (Spark.Error.DslError) [MyRobot]
inference -> model -> detector defined in lib/my_robot.ex:5::
  The model :detector is fetched from a URL but declares no
`sha256`. A download is only placed in the build once its hash matches.
```

Only `http` and `https` URLs are fetched. Redirects are followed, and HTTPS
certificates are checked against the operating system's trusted
certificates.

### Get the hash

Download the file once and hash it:

```bash
curl -L -o yolox_nano.onnx https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.onnx
sha256sum yolox_nano.onnx        # shasum -a 256 on macOS
```

Prefer a hash the model's publisher gives, where there is one: hashing a
download you just made only proves later builds get the same bytes you did.

The compiler won't tell you the hash of a model with no `sha256` — it fails
before downloading anything. A model with the wrong `sha256` is downloaded,
and the build fails with the hash it found:

```
error: bb_inference: MyRobot model :detector: SHA-256 mismatch for https://example.com/model.onnx: declared 0000000000000000000000000000000000000000000000000000000000000000, got e80bf54a123abc3fdc6ce6c20229def0d384f0357703301a6d30d0b0a30db2bf. The download has been deleted from the cache.
```

The hash in that message is of whatever the server sent, so it is no more
trustworthy than hashing the download yourself.

## From a file in the project

Give a path relative to the project root:

```elixir
model :detector do
  runtime BB.Inference.TFLite
  source "models/detector.tflite"
  codec BB.Estimator.ObjectDetection.FinalDetections
end
```

`sha256` is optional here. Declare it anyway if the file is also published
or copied anywhere else, so the build checks it placed the file you meant.

Editing the file is noticed: the next build places it again.

## From an archive

Some models are published inside an archive with their labels or a README.
Give the archive as `source`, and the path of the model inside it as
`archive_member`. `sha256` is the hash of the member, not of the archive:

```elixir
model :detector do
  runtime BB.Inference.TFLite
  source "https://storage.googleapis.com/download.tensorflow.org/models/tflite/coco_ssd_mobilenet_v1_1.0_quant_2018_06_29.zip"
  archive_member "detect.tflite"
  sha256 "e4b118e5e4531945de2e659742c7c590f7536f8d0ed26d135abcfe83b4779d13"
  codec {BB.Estimator.ObjectDetection.FinalDetections, mean: 127.5, std: 127.5}
  labels BB.Estimator.ObjectDetection.Labels.coco90()
end
```

The format comes from the source's name: `.zip`, `.tar`, `.tar.gz` or
`.tgz`. To find the member's path and hash, list and extract it:

```bash
unzip -l coco_ssd_mobilenet_v1_1.0_quant_2018_06_29.zip
unzip -p coco_ssd_mobilenet_v1_1.0_quant_2018_06_29.zip detect.tflite | sha256sum
```

`archive_member` is required for an archive, and refused for anything
else; either mistake fails to compile. An archive that doesn't contain the
member fails the build.

## Where the artefact goes

Each build places the artefact at

```
priv/bb_inference/<Robot>/<model><extension>
```

in the application that defines the robot — `priv/bb_inference/MyRobot/detector.onnx`
for the first example. The extension is the artefact's own, from
`archive_member` for an archive and from `source` otherwise.
`BB.Inference.Artefact.path/2` finds it at runtime.

These files are rebuilt from your declarations, so don't commit them. The
installer adds `/priv/bb_inference/` to `.gitignore`; add it yourself if you
installed by hand.

An artefact that is already placed and whose declaration hasn't changed is
left alone, without hashing it again. A model you remove from the robot has
its artefact removed from `priv` on the next build. `mix clean` removes them
all.

## Include it in a release

Nothing to do: `priv` is part of every OTP release, and `mix release`
compiles the project first, which places the artefacts. A Nerves firmware
build is a release too.

Check a release has them with:

```bash
MIX_ENV=prod mix release
ls _build/prod/rel/my_app/lib/my_app-*/priv/bb_inference/
```

Each Mix environment places its own copy, so the first `MIX_ENV=prod` build
places them again — from the download cache, not the network. See
[Build offline or in CI](build-offline-or-in-ci.md).

## When it goes wrong

| What happened | When you find out |
|---|---|
| URL with no `sha256`, or `archive_member` missing or misplaced | Compiling the robot |
| Hash doesn't match | `mix compile` fails |
| Local file or archive member doesn't exist | `mix compile` fails |
| Download failed | `mix compile` warns; the model fails to load when the robot starts |

A model whose artefact isn't there fails to load with a
`BB.Error.Invalid.Inference.ArtefactMissing` saying where it looked. See the
[error reference](../reference/error-types.md).
