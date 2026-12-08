# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Image do
  @moduledoc """
  Turns a camera frame into a model's image input, and model coordinates back
  into frame coordinates. Every image codec calls this rather than doing its
  own conversion.

  A codec takes the image conventions as options, with its own defaults, by
  merging `options_schema/1` into its `c:BB.Inference.ModelCodec.options_schema/0`:

      def options_schema do
        Spark.Options.new!(Image.options_schema(colour: :bgr, resize: :letterbox, pad: 114))
      end

  In `c:BB.Inference.ModelCodec.fit/2` it builds a spec from the model's
  description and input tensor with `spec/3`, and in
  `c:BB.Inference.ModelCodec.encode/2` it calls `prepare/2` with the frame.

  ## Who does the work

  The model's runtime prepares the image, through its
  `c:BB.Inference.Runtime.prepare_image/2`, so each runtime can use the tools
  that suit it: `BB.Inference.OpenCV` prepares images in OpenCV, and a runtime
  built on Nx can use `BB.Inference.Image.Nx`. A codec never needs to know
  which. Fitting fails if the runtime can't prepare images.

  ## The conversion

  1. I420 to RGB or BGR (`:colour`).
  2. Resize to the model's input: `:stretch` to fill it, or `:letterbox` to
     fit it keeping the aspect ratio, padded with grey `:pad`, aligned
     `:top_left` or `:centre` (`:letterbox_align`).
  3. Normalise each channel: the model sees `(pixel - mean) / std`, with
     `:mean` and `:std` given per channel in the model's channel order, or
     as one number for all three.
  4. Quantise, if the input tensor is quantised: `real / scale + zero_point`,
     rounded and saturated to the tensor's type.

  Steps 3 and 4 fold into one affine step per channel, `raw = pixel * alpha +
  beta`, worked out once by `spec/3`. The result is laid out NCHW or NHWC to
  match the tensor's shape.
  """

  alias BB.Inference.Description
  alias BB.Inference.Description.Tensor
  alias BB.Inference.Quantisation

  defmodule Spec do
    @moduledoc """
    How to prepare frames for one model input; built by
    `BB.Inference.Image.spec/3`.

    `alpha` and `beta` are the per-channel affine step, in the model's channel
    order, that normalises and quantises in one: `raw = pixel * alpha + beta`.
    `runtime` is the runtime that prepares it.
    """

    defstruct [
      :name,
      :runtime,
      :width,
      :height,
      :layout,
      :type,
      :colour,
      :resize,
      :letterbox_align,
      :pad,
      :alpha,
      :beta
    ]

    @type t :: %__MODULE__{
            name: String.t(),
            runtime: module(),
            width: pos_integer(),
            height: pos_integer(),
            layout: :nchw | :nhwc,
            type: Nx.Type.t(),
            colour: :rgb | :bgr,
            resize: :stretch | :letterbox,
            letterbox_align: :top_left | :centre,
            pad: 0..255,
            alpha: {float(), float(), float()},
            beta: {float(), float(), float()}
          }
  end

  defmodule Transform do
    @moduledoc """
    Maps model-input pixels back to frame pixels:
    `frame_x = (x - offset_x) * scale_x`, and likewise for `y`.
    """

    defstruct [:scale_x, :scale_y, :offset_x, :offset_y, :width, :height]

    @type t :: %__MODULE__{
            scale_x: float(),
            scale_y: float(),
            offset_x: number(),
            offset_y: number(),
            width: pos_integer(),
            height: pos_integer()
          }
  end

  @typedoc """
  A camera frame: a `BB.Message.Camera.Frame`, or anything with the same
  fields. Typed as a map so this package needn't depend on `bb_camera`.
  """
  @type frame :: %{
          required(:format) => term(),
          required(:width) => pos_integer(),
          required(:height) => pos_integer(),
          required(:data) => binary(),
          optional(atom()) => term()
        }

  @supported_types [{:u, 8}, {:s, 8}, {:f, 32}]

  @doc """
  The image convention options, with `defaults` overriding the generic ones.
  """
  @spec options_schema(keyword()) :: keyword()
  def options_schema(defaults \\ []) do
    [
      colour: [
        type: {:in, [:rgb, :bgr]},
        default: Keyword.get(defaults, :colour, :rgb),
        doc: "The channel order the model takes."
      ],
      resize: [
        type: {:in, [:stretch, :letterbox]},
        default: Keyword.get(defaults, :resize, :stretch),
        doc: """
        `:stretch` to fill the model's input, ignoring the aspect ratio, or
        `:letterbox` to fit it, keeping the aspect ratio and padding the rest.
        """
      ],
      letterbox_align: [
        type: {:in, [:top_left, :centre]},
        default: Keyword.get(defaults, :letterbox_align, :top_left),
        doc: "Where a letterboxed image sits in the model's input."
      ],
      pad: [
        type: {:in, 0..255},
        default: Keyword.get(defaults, :pad, 0),
        doc: "The grey level letterbox padding is filled with."
      ],
      mean: [
        type: {:custom, __MODULE__, :validate_channels, [:mean]},
        default: Keyword.get(defaults, :mean, 0.0),
        doc: """
        Subtracted from each channel before dividing by `:std`: one number,
        or `{c1, c2, c3}` in the model's channel order.
        """
      ],
      std: [
        type: {:custom, __MODULE__, :validate_channels, [:std]},
        default: Keyword.get(defaults, :std, 1.0),
        doc: """
        Each channel is divided by this after subtracting `:mean`: one
        number, or `{c1, c2, c3}` in the model's channel order.
        """
      ]
    ]
  end

  @doc false
  @spec validate_channels(term(), :mean | :std) ::
          {:ok, {float(), float(), float()}} | {:error, String.t()}
  def validate_channels(value, kind) when is_number(value),
    do: validate_channels({value, value, value}, kind)

  def validate_channels({a, b, c}, :std) when is_number(a) and is_number(b) and is_number(c) do
    if a != 0 and b != 0 and c != 0,
      do: {:ok, {a * 1.0, b * 1.0, c * 1.0}},
      else: {:error, "expected std to be non-zero, got: #{inspect({a, b, c})}"}
  end

  def validate_channels({a, b, c}, :mean) when is_number(a) and is_number(b) and is_number(c),
    do: {:ok, {a * 1.0, b * 1.0, c * 1.0}}

  def validate_channels(value, kind),
    do:
      {:error, "expected #{kind} to be a number or a three-element tuple, got: #{inspect(value)}"}

  @doc """
  Build a spec for preparing frames for `tensor`, one of `description`'s
  inputs: an image of shape `{1, 3, height, width}` (NCHW) or
  `{1, height, width, 3}` (NHWC), of type `u8`, `s8` or `f32`. `opts` are the
  image options, validated.

  On a tensor it can't prepare, or a runtime that can't prepare images,
  returns a sentence saying what it expected.
  """
  @spec spec(Description.t(), Tensor.t(), keyword()) :: {:ok, Spec.t()} | {:error, String.t()}
  def spec(%Description{runtime: runtime}, %Tensor{} = tensor, opts) do
    with :ok <- prepares_images(runtime),
         {:ok, layout, width, height} <- layout(tensor.shape),
         :ok <- supported_type(tensor.type),
         {:ok, alpha, beta} <- affine(opts, tensor.quantisation) do
      {:ok,
       %Spec{
         name: tensor.name,
         runtime: runtime,
         width: width,
         height: height,
         layout: layout,
         type: tensor.type,
         colour: Keyword.fetch!(opts, :colour),
         resize: Keyword.fetch!(opts, :resize),
         letterbox_align: Keyword.fetch!(opts, :letterbox_align),
         pad: Keyword.fetch!(opts, :pad),
         alpha: alpha,
         beta: beta
       }}
    end
  end

  @doc """
  Convert a `{:raw, :I420}` frame into the model's input tensor, with the
  transform that maps the model's pixels back to the frame's, using the
  runtime the spec was built for.
  """
  @spec prepare(frame(), Spec.t()) ::
          {:ok, Nx.Tensor.t(), Transform.t()} | {:error, term()}
  def prepare(%{format: {:raw, :I420}} = frame, %Spec{runtime: runtime} = spec),
    do: runtime.prepare_image(frame, spec)

  def prepare(%{format: format}, _spec), do: {:error, {:unsupported_format, format}}

  @doc """
  The transform for preparing a `frame_width` x `frame_height` frame for
  `spec`, and the size the frame is resized to before any letterbox padding,
  as `{transform, {resized_width, resized_height}, {left, top}}`.

  Runtimes call this so that every runtime resizes and pads the same way.
  """
  @spec layout_frame(pos_integer(), pos_integer(), Spec.t()) ::
          {Transform.t(), {pos_integer(), pos_integer()}, {non_neg_integer(), non_neg_integer()}}
  def layout_frame(frame_width, frame_height, %Spec{resize: :stretch} = spec) do
    {%Transform{
       scale_x: frame_width / spec.width,
       scale_y: frame_height / spec.height,
       offset_x: 0,
       offset_y: 0,
       width: frame_width,
       height: frame_height
     }, {spec.width, spec.height}, {0, 0}}
  end

  def layout_frame(frame_width, frame_height, %Spec{resize: :letterbox} = spec) do
    ratio = min(spec.width / frame_width, spec.height / frame_height)
    resized_width = min(round(frame_width * ratio), spec.width)
    resized_height = min(round(frame_height * ratio), spec.height)

    {left, top} =
      letterbox_offset(
        spec.letterbox_align,
        spec.width - resized_width,
        spec.height - resized_height
      )

    {%Transform{
       scale_x: frame_width / resized_width,
       scale_y: frame_height / resized_height,
       offset_x: left,
       offset_y: top,
       width: frame_width,
       height: frame_height
     }, {resized_width, resized_height}, {left, top}}
  end

  @doc """
  Map a box in model-input pixels to frame pixels, clipped to the frame.
  """
  @spec to_frame({number(), number(), number(), number()}, Transform.t()) ::
          {float(), float(), float(), float()}
  def to_frame({x1, y1, x2, y2}, %Transform{} = transform) do
    {frame_x(x1, transform), frame_y(y1, transform), frame_x(x2, transform),
     frame_y(y2, transform)}
  end

  defp frame_x(x, t), do: ((x - t.offset_x) * t.scale_x) |> max(0.0) |> min(t.width * 1.0)
  defp frame_y(y, t), do: ((y - t.offset_y) * t.scale_y) |> max(0.0) |> min(t.height * 1.0)

  defp prepares_images(runtime) when is_atom(runtime) and not is_nil(runtime) do
    Code.ensure_loaded(runtime)

    if function_exported?(runtime, :prepare_image, 2),
      do: :ok,
      else: {:error, "a runtime that can prepare images, which #{inspect(runtime)} can't"}
  end

  defp prepares_images(nil), do: {:error, "a description that names its runtime"}

  defp layout({1, 3, height, width}) when is_integer(height) and is_integer(width),
    do: {:ok, :nchw, width, height}

  defp layout({1, height, width, 3}) when is_integer(height) and is_integer(width),
    do: {:ok, :nhwc, width, height}

  defp layout(_shape),
    do:
      {:error,
       "an image input of {1, 3, height, width} or {1, height, width, 3}, with a fixed height and width"}

  defp supported_type(type) when type in @supported_types, do: :ok

  defp supported_type(type),
    do: {:error, "an image input of type u8, s8 or f32, not #{inspect(type)}"}

  defp affine(_opts, %Quantisation{axis: axis}) when not is_nil(axis),
    do: {:error, "an image input quantised per tensor, not per axis"}

  # raw = ((pixel - mean) / std) * q_alpha + q_beta = pixel * alpha + beta
  defp affine(opts, quantisation) do
    {q_alpha, q_beta} = Quantisation.affine(quantisation)
    {m1, m2, m3} = Keyword.fetch!(opts, :mean)
    {s1, s2, s3} = Keyword.fetch!(opts, :std)

    alpha = {q_alpha / s1, q_alpha / s2, q_alpha / s3}
    beta = {q_beta - q_alpha * m1 / s1, q_beta - q_alpha * m2 / s2, q_beta - q_alpha * m3 / s3}
    {:ok, alpha, beta}
  end

  defp letterbox_offset(:top_left, _spare_x, _spare_y), do: {0, 0}
  defp letterbox_offset(:centre, spare_x, spare_y), do: {div(spare_x, 2), div(spare_y, 2)}
end
