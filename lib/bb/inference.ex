# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference do
  @moduledoc """
  Declares machine-learning models on a robot and runs them.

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
      end

  A model is one artefact, the `BB.Inference.Runtime` that executes it, and the
  `BB.Inference.ModelCodec` that converts to and from the artefact's own
  conventions. The codec also says what task the model performs.

  ## Models are controllers

  Each `model` is lowered into a robot-level `controller` of the same name,
  running `BB.Inference.ModelController`. It shares the namespace every
  controller, sensor, actuator, link and joint shares, and its restarts count
  against the topology supervisor's budget like any other controller's. It
  defaults to `simulation: :omit`.

  ## Referring to a model

  A component names a model through an ordinary option typed with
  `model_ref/1`:

      use BB.Estimator,
        options_schema: [
          model: [type: BB.Inference.model_ref(:object_detection), required: true]
        ]

  Compiling the robot fails if that option names a model the robot doesn't
  declare, or one whose codec performs a different task.

  ## Artefacts

  Artefacts are fetched at build time by the `:bb_inference` compiler, which
  places them under the application's `priv`. See
  `Mix.Tasks.Compile.BbInference`.
  """

  alias BB.Error.State.Inference.{ModelNotRunning, ModelUnavailable}
  alias BB.Inference.Description
  alias BB.Inference.Dsl.Model
  alias BB.Inference.LoadedModel
  alias Spark.Dsl.Extension

  @model %Spark.Dsl.Entity{
    name: :model,
    describe: """
    A model artefact, the runtime that executes it and the codec that speaks
    its conventions.

    Lowered into a robot-level `controller` of the same name.
    """,
    examples: [
      """
      model :detector do
        runtime BB.Inference.TFLite
        source "https://storage.googleapis.com/download.tensorflow.org/models/tflite/coco_ssd_mobilenet_v1_1.0_quant_2018_06_29.zip"
        archive_member "detect.tflite"
        sha256 "e4b118e5e4531945de2e659742c7c590f7536f8d0ed26d135abcfe83b4779d13"
        codec {BB.Estimator.ObjectDetection.FinalDetections, mean: 127.5, std: 127.5}
      end
      """
    ],
    target: Model,
    identifier: :name,
    args: [:name],
    schema: [
      name: [type: :atom, required: true, doc: "A unique name for the model."],
      runtime: [
        type:
          {:or,
           [
             {:behaviour, BB.Inference.Runtime},
             {:tuple, [{:behaviour, BB.Inference.Runtime}, :keyword_list]}
           ]},
        required: true,
        doc: "The runtime that loads and executes the artefact, with any options it takes."
      ],
      source: [
        type: :string,
        required: true,
        doc: """
        Where to fetch the artefact from: an `http` or `https` URL, or a path
        relative to the project root.
        """
      ],
      archive_member: [
        type: :string,
        doc: """
        When `source` is an archive (`.zip`, `.tar`, `.tar.gz` or `.tgz`), the
        path of the artefact inside it.
        """
      ],
      sha256: [
        type: {:custom, __MODULE__, :validate_sha256, []},
        doc: """
        The artefact's SHA-256, hex encoded. For an archive, the hash of the
        member, not of the archive. Required when `source` is a URL.
        """
      ],
      codec: [
        type:
          {:or,
           [
             {:behaviour, BB.Inference.ModelCodec},
             {:tuple, [{:behaviour, BB.Inference.ModelCodec}, :keyword_list]}
           ]},
        required: true,
        doc: """
        The codec that converts inputs to and outputs from this artefact, with
        options overriding its conventions. Validated against the codec's
        `options_schema/0` at compile time.
        """
      ],
      labels: [
        type: {:list, :string},
        default: [],
        doc: "Class labels, by index."
      ],
      simulation: [
        type: {:in, [:omit, :start]},
        default: :omit,
        doc: """
        Whether the model runs when the robot is started in simulation. A
        component naming an omitted model cannot start in simulation.
        """
      ]
    ]
  }

  @inference %Spark.Dsl.Section{
    name: :inference,
    describe: "Models available to this robot's components.",
    entities: [@model]
  }

  use Extension,
    sections: [@inference],
    transformers: [
      BB.Inference.Transformers.AddModelControllers,
      BB.Inference.Transformers.ValidateModelReferences
    ]

  @doc """
  An option type for a component option that names a model performing `task`.

      options_schema: [model: [type: BB.Inference.model_ref(:object_detection), required: true]]
  """
  @spec model_ref(atom()) :: {:custom, module(), atom(), [atom()]}
  def model_ref(task) when is_atom(task), do: {:custom, BB.Inference.ModelRef, :validate, [task]}

  @doc "The models declared on `robot`."
  @spec models(module()) :: [Model.t()]
  def models(robot), do: Extension.get_entities(robot, [:inference])

  @doc """
  Fetch a loaded model: its description, its codec fitted to that
  description, and its labels.

  Waits for the model to finish loading. Returns
  `{:error, %BB.Error.State.Inference.ModelNotRunning{}}` when no process is
  running the model, which in simulation is the default, and
  `{:error, %BB.Error.State.Inference.ModelUnavailable{}}` when the model
  stops while loading.
  """
  @spec loaded_model(module(), atom()) :: {:ok, LoadedModel.t()} | {:error, Exception.t()}
  def loaded_model(robot, model) do
    with :ok <- running(robot, model) do
      call(robot, model, :loaded_model, :infinity)
    end
  end

  @doc "Describe a loaded model's inputs and outputs."
  @spec describe(module(), atom()) :: {:ok, Description.t()} | {:error, Exception.t()}
  def describe(robot, model) do
    with {:ok, %LoadedModel{description: description}} <- loaded_model(robot, model) do
      {:ok, description}
    end
  end

  @doc """
  Run a model on named input tensors, returning named output tensors, both in
  the model's own types.
  """
  @spec run(module(), atom(), %{String.t() => Nx.Tensor.t()}, timeout()) ::
          {:ok, %{String.t() => Nx.Tensor.t()}} | {:error, term()}
  def run(robot, model, inputs, timeout \\ 5_000) do
    metadata = %{robot: robot, model: model}

    BB.Telemetry.span([:bb, :inference, :run], metadata, fn ->
      {call(robot, model, {:run, inputs}, timeout), metadata}
    end)
  end

  @doc """
  Encode `input` with the model's codec, run the model and decode its outputs.

  What `input` and the result are depends on the codec's task. Encoding and
  decoding run in the calling process; only the model itself runs in the
  model's process.

  Each stage is a `:telemetry` span: `[:bb, :inference, :encode]`,
  `[:bb, :inference, :run]` and `[:bb, :inference, :decode]`, with
  `%{robot: robot, model: name}` metadata.
  """
  @spec infer(module(), LoadedModel.t(), term(), timeout()) :: {:ok, term()} | {:error, term()}
  def infer(robot, %LoadedModel{} = loaded, input, timeout \\ 5_000) do
    %LoadedModel{name: name, codec: codec, codec_state: codec_state} = loaded
    metadata = %{robot: robot, model: name}

    with {:ok, inputs, context} <-
           BB.Telemetry.span([:bb, :inference, :encode], metadata, fn ->
             {codec.encode(input, codec_state), metadata}
           end),
         {:ok, outputs} <- run(robot, name, inputs, timeout) do
      BB.Telemetry.span([:bb, :inference, :decode], metadata, fn ->
        {codec.decode(outputs, context, codec_state), metadata}
      end)
    end
  end

  @doc false
  @spec validate_sha256(term()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_sha256(value) when is_binary(value) do
    if value =~ ~r/\A[0-9a-fA-F]{64}\z/,
      do: {:ok, String.downcase(value)},
      else: {:error, "expected 64 hexadecimal characters, got: #{inspect(value)}"}
  end

  def validate_sha256(value),
    do: {:error, "expected a hex-encoded SHA-256 string, got: #{inspect(value)}"}

  defp call(robot, model, message, timeout) do
    BB.Process.call(robot, model, message, timeout)
  catch
    :exit, reason ->
      {:error, ModelUnavailable.exception(robot: robot, model: model, reason: reason)}
  end

  defp running(robot, model) do
    case BB.Process.whereis(robot, model) do
      :undefined ->
        {:error,
         ModelNotRunning.exception(
           robot: robot,
           model: model,
           simulation: BB.Robot.Runtime.simulation_mode(robot)
         )}

      _pid ->
        :ok
    end
  end
end
