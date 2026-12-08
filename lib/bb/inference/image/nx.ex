# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Image.Nx do
  @moduledoc """
  Prepares a model's image input in Nx, for runtimes with no image tools of
  their own: `BB.Inference.TFLite`, and the test runtime
  `BB.Inference.Test.ScriptedRuntime`.

  A runtime delegates its `c:BB.Inference.Runtime.prepare_image/2` here:

      @impl BB.Inference.Runtime
      defdelegate prepare_image(frame, spec), to: BB.Inference.Image.Nx, as: :prepare

  The conversion follows `BB.Inference.Image`: I420 to RGB or BGR with
  OpenCV's BT.601 coefficients, a bilinear resize (`NxImage.resize/3`),
  letterbox padding, the per-channel affine step, and rounding and saturation
  to the tensor's type.

  ## Backends

  The work is a `defn`, so it runs on whatever Nx compiler and backend the
  application configures. On Nx's default binary backend it is far too slow
  for camera frames - seconds a frame - so configure a compiled one, such as
  EXLA:

      config :nx, default_backend: EXLA.Backend
      config :nx, :default_defn_options, compiler: EXLA

  Results differ slightly from `BB.Inference.OpenCV`'s, because the two
  resize differently at the edges. A model doesn't notice.
  """

  import Nx.Defn

  alias BB.Inference.Image
  alias BB.Inference.Image.Spec

  # OpenCV's fixed-point coefficients for BT.601 limited-range YUV to RGB.
  @luma 1.164
  @v_to_red 1.596
  @v_to_green -0.813
  @u_to_green -0.391
  @u_to_blue 2.018

  @doc """
  Convert a `{:raw, :I420}` frame into the input tensor `spec` describes,
  with the transform back to the frame.
  """
  @spec prepare(Image.frame(), Spec.t()) ::
          {:ok, Nx.Tensor.t(), Image.Transform.t()} | {:error, term()}
  def prepare(%{format: {:raw, :I420}, width: width, height: height, data: data}, %Spec{} = spec) do
    {transform, {resized_width, resized_height}, {left, top}} =
      Image.layout_frame(width, height, spec)

    luma_size = width * height
    chroma_size = div(width, 2) * div(height, 2)

    opts = [
      frame: {height, width},
      chroma: {div(height, 2), div(width, 2)},
      luma_size: luma_size,
      chroma_size: chroma_size,
      v_offset: luma_size + chroma_size,
      resized: {resized_height, resized_width},
      padding: [
        {top, spec.height - resized_height - top, 0},
        {left, spec.width - resized_width - left, 0},
        {0, 0, 0}
      ],
      colour: spec.colour,
      type: spec.type,
      layout: spec.layout
    ]

    tensor =
      convert(
        Nx.from_binary(data, {:u, 8}),
        Nx.tensor(Tuple.to_list(spec.alpha), type: {:f, 32}),
        Nx.tensor(Tuple.to_list(spec.beta), type: {:f, 32}),
        Nx.tensor(spec.pad, type: {:f, 32}),
        opts
      )

    {:ok, tensor, transform}
  end

  def prepare(%{format: format}, _spec), do: {:error, {:unsupported_format, format}}

  defnp convert(planes, alpha, beta, pad, opts \\ []) do
    luma =
      planes
      |> Nx.slice([0], [opts[:luma_size]])
      |> Nx.reshape(opts[:frame])
      |> Nx.as_type({:f, 32})

    u = planes |> Nx.slice([opts[:luma_size]], [opts[:chroma_size]]) |> chroma(opts)
    v = planes |> Nx.slice([opts[:v_offset]], [opts[:chroma_size]]) |> chroma(opts)

    c = (luma - 16) * @luma
    red = c + @v_to_red * v
    green = c + @v_to_green * v + @u_to_green * u
    blue = c + @u_to_blue * u

    red
    |> channels(green, blue, opts[:colour])
    |> to_pixels()
    |> NxImage.resize(opts[:resized], method: :bilinear, antialias: false)
    |> to_pixels()
    |> Nx.pad(pad, opts[:padding])
    |> Nx.multiply(alpha)
    |> Nx.add(beta)
    |> cast(opts[:type])
    |> lay_out(opts[:layout])
  end

  # Each chroma sample covers a 2x2 block of pixels.
  defnp chroma(plane, opts \\ []) do
    {chroma_height, chroma_width} = opts[:chroma]

    plane
    |> Nx.as_type({:f, 32})
    |> Nx.subtract(128)
    |> Nx.reshape({chroma_height, 1, chroma_width, 1})
    |> Nx.broadcast({chroma_height, 2, chroma_width, 2})
    |> Nx.reshape(opts[:frame])
  end

  # Whole, saturated pixel values, as OpenCV's `u8` matrices hold between
  # steps.
  defnp(to_pixels(image), do: image |> Nx.round() |> Nx.clip(0, 255))

  deftransformp(channels(red, green, blue, :rgb), do: Nx.stack([red, green, blue], axis: -1))
  deftransformp(channels(red, green, blue, :bgr), do: Nx.stack([blue, green, red], axis: -1))

  deftransformp(cast(image, {:f, _} = type), do: Nx.as_type(image, type))

  deftransformp cast(image, type) do
    image
    |> Nx.round()
    |> Nx.clip(Nx.Constants.min_finite(type), Nx.Constants.max_finite(type))
    |> Nx.as_type(type)
  end

  deftransformp(lay_out(image, :nhwc), do: Nx.new_axis(image, 0))

  deftransformp(lay_out(image, :nchw),
    do: image |> Nx.transpose(axes: [2, 0, 1]) |> Nx.new_axis(0)
  )
end
