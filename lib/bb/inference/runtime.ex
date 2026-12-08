# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Runtime do
  @moduledoc """
  Behaviour for loading and executing a model artefact.

  A runtime is only ever called from the model's own process,
  `BB.Inference.ModelController`: `load/2` once, then `describe/1` and `run/2`
  for as long as the process lives, and `unload/1`, if the runtime defines it,
  when the process stops.

  ## Raw values

  `run/2` takes and returns tensors in the model's own types. A quantised
  model takes and gives raw integers: the runtime reports each tensor's scale
  and zero point through `describe/1`, and `run/2` never quantises or
  dequantises. Outputs are dequantised by the model's codec, only where it
  reads them - see `BB.Inference.Quantisation`. Image inputs are quantised as
  they are prepared - see "Preparing images".

  ## Capabilities

  `can?/1` answers questions about what the runtime supports, after
  `Ash.DataLayer.can?/2`. Capabilities in use:

  - `:describe_names`, `:describe_shapes`, `:describe_types`,
    `:describe_layout`, `:describe_quantisation` - whether `describe/1` reports
    that field
  - `{:format, format}` - whether it loads artefacts in `format`, such as
    `:onnx` or `:tflite`
  - `{:accelerator, accelerator}` - whether it can confirm it is running on
    `accelerator`
  - `:unload` - whether unloading frees the model's resources
    deterministically

  An unknown capability is `false`.

  ## Preparing images

  `prepare_image/2` turns a camera frame into an image input, as
  `BB.Inference.Image` describes, so that each runtime can use the image tools
  that suit it. It runs in the calling component's process, not the model's,
  and takes no handle. Preparing an image folds its normalisation and its
  input quantisation into one affine step, so here, and only here, a runtime
  quantises. A runtime without image tools of its own delegates to
  `BB.Inference.Image.Nx`. One that leaves `prepare_image/2` undefined can't
  run image models: their codecs fail to fit.
  """

  alias BB.Inference.Description

  @type handle :: term()
  @type capability :: atom() | {atom(), term()}

  @doc """
  Load the artefact at `path`, with the options given on the model's
  `runtime`.

  `unload/1` is only ever called with a handle this returned, so a load that
  fails part-way must release whatever it had already acquired before
  returning `{:error, reason}`.
  """
  @callback load(path :: Path.t(), opts :: keyword()) :: {:ok, handle()} | {:error, term()}

  @doc "Describe the loaded model. Fields the runtime cannot report are `nil`."
  @callback describe(handle()) :: Description.t()

  @doc "Run the model on named inputs, returning named outputs, in the model's own types."
  @callback run(handle(), %{String.t() => Nx.Tensor.t()}) ::
              {:ok, %{String.t() => Nx.Tensor.t()}} | {:error, term()}

  @doc "Whether the runtime supports `capability`."
  @callback can?(capability()) :: boolean()

  @doc """
  Release what `load/2` acquired. Called when the model's process stops,
  including when its supervisor shuts it down. A runtime whose resources are
  only released by garbage collection leaves it undefined.
  """
  @callback unload(handle()) :: :ok

  @doc """
  Convert a `{:raw, :I420}` frame into the image input `spec` describes, with
  the transform from the model's pixels back to the frame's. Lay the frame
  out with `BB.Inference.Image.layout_frame/3`, so every runtime resizes and
  pads alike.
  """
  @callback prepare_image(BB.Inference.Image.frame(), BB.Inference.Image.Spec.t()) ::
              {:ok, Nx.Tensor.t(), BB.Inference.Image.Transform.t()} | {:error, term()}

  @optional_callbacks prepare_image: 2, unload: 1
end
