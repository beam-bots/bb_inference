# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Transformers.AddModelControllers do
  @moduledoc """
  Checks each `model` and lowers it into a `controller` of the same name
  running `BB.Inference.ModelController`.

  The checks:

  - the name isn't already taken by another component, so the error points at
    the `model` rather than at the controller it would have become;
  - a URL source declares a `sha256`;
  - `archive_member` is given exactly when the source is an archive;
  - the codec's options are valid against its `options_schema/0`. The model
    carries them forward with the codec's defaults applied.

  It also records each model's artefact in a persisted module attribute,
  which the `:bb_inference` compiler reads from the `.beam` file without
  loading the module.

  These are checks in a transformer rather than a verifier because Spark
  reports verifier errors as warnings, and the module still compiles.
  """

  use Spark.Dsl.Transformer

  alias BB.Inference.Artefact
  alias BB.Inference.Dsl.Model
  alias Spark.Dsl.Entity
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  @attribute :bb_inference_artefacts

  @doc false
  @spec attribute() :: atom()
  def attribute, do: @attribute

  @impl true
  def before?(BB.Dsl.UniquenessTransformer), do: true
  def before?(BB.Dsl.ValidateChildSpecBehavioursTransformer), do: true
  def before?(BB.Dsl.RobotTransformer), do: true
  def before?(BB.Dsl.SupervisorTransformer), do: true
  def before?(_), do: false

  @impl true
  def after?(BB.Dsl.DefaultNameTransformer), do: true
  def after?(_), do: false

  @impl true
  def transform(dsl) do
    robot = Transformer.get_persisted(dsl, :module)
    taken = taken_names(dsl)

    dsl
    |> Transformer.get_entities([:inference])
    |> Enum.reduce_while({:ok, dsl, []}, fn model, {:ok, dsl, artefacts} ->
      case lower(dsl, robot, model, taken) do
        {:ok, dsl, artefact} -> {:cont, {:ok, dsl, [artefact | artefacts]}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, dsl, artefacts} -> {:ok, persist(dsl, Enum.reverse(artefacts))}
      error -> error
    end
  end

  defp lower(dsl, robot, model, taken) do
    with :ok <- check_name(robot, model, taken),
         :ok <- check_checksum(robot, model),
         :ok <- check_archive(robot, model),
         {:ok, model} <- validate_codec(robot, model),
         {:ok, controller} <- build_controller(model) do
      dsl =
        dsl
        |> Transformer.replace_entity([:inference], model, &(&1.name == model.name))
        |> Transformer.add_entity([:controllers], controller)

      {:ok, dsl, artefact(robot, model)}
    end
  end

  defp build_controller(%Model{} = model) do
    Transformer.build_entity(BB.Dsl, [:controllers], :controller,
      name: model.name,
      simulation: model.simulation,
      child_spec: {BB.Inference.ModelController, model: model}
    )
  end

  defp artefact(robot, model) do
    %{
      model: model.name,
      source: model.source,
      archive_member: model.archive_member,
      sha256: model.sha256,
      path: Artefact.relative_path(robot, model)
    }
  end

  defp persist(dsl, artefacts) do
    attribute = @attribute

    Transformer.eval(
      dsl,
      [],
      quote do
        Module.register_attribute(__MODULE__, unquote(attribute), persist: true)
        Module.put_attribute(__MODULE__, unquote(attribute), unquote(Macro.escape(artefacts)))
      end
    )
  end

  defp check_name(robot, %Model{name: name} = model, taken) do
    if MapSet.member?(taken, name) do
      error(robot, model, """
      The model #{inspect(name)} has the same name as another component of this
      robot. A model runs as a controller, and every controller, sensor,
      actuator, link and joint shares one namespace.
      """)
    else
      :ok
    end
  end

  defp check_checksum(robot, %Model{sha256: nil, source: source} = model) do
    if Artefact.url?(source) do
      error(robot, model, """
      The model #{inspect(model.name)} is fetched from a URL but declares no
      `sha256`. A download is only placed in the build once its hash matches.
      """)
    else
      :ok
    end
  end

  defp check_checksum(_robot, _model), do: :ok

  defp check_archive(robot, %Model{source: source, archive_member: member} = model) do
    case {Artefact.archive_format(source), member} do
      {nil, nil} ->
        :ok

      {nil, _member} ->
        error(robot, model, """
        The model #{inspect(model.name)} declares `archive_member`, but its
        source isn't an archive this package can open (.zip, .tar, .tar.gz or
        .tgz): #{source}
        """)

      {_format, nil} ->
        error(robot, model, """
        The model #{inspect(model.name)} is fetched from an archive, but
        doesn't say which file in it is the artefact. Declare
        `archive_member`.
        """)

      {_format, _member} ->
        :ok
    end
  end

  defp validate_codec(robot, %Model{codec: codec} = model) do
    {module, opts} = module_and_options(codec)
    Code.ensure_compiled!(module)

    case Spark.Options.validate(opts, module.options_schema()) do
      {:ok, validated} ->
        {:ok, %{model | codec: {module, validated}}}

      {:error, error} ->
        error(robot, model, """
        The model #{inspect(model.name)}'s codec options are invalid for
        #{inspect(module)}: #{Exception.message(error)}
        """)
    end
  end

  defp module_and_options({module, opts}), do: {module, opts}
  defp module_and_options(module), do: {module, []}

  defp error(robot, model, message) do
    {:error,
     DslError.exception(
       module: robot,
       path: [:inference, :model, model.name],
       location: Entity.anno(model),
       message: message
     )}
  end

  # The same names `BB.Dsl.UniquenessTransformer` counts, so a clash it would
  # report against the generated controller is reported here first.
  defp taken_names(dsl) do
    [[:sensors], [:controllers], [:topology], [:parameters]]
    |> Enum.flat_map(&Transformer.get_entities(dsl, &1))
    |> collect_names(MapSet.new())
  end

  defp collect_names(%Localize.Unit{}, names), do: names
  defp collect_names(%Decimal{}, names), do: names
  defp collect_names(%BB.Dsl.Estimator.Input{}, names), do: names
  defp collect_names(%BB.Dsl.Estimator.Output{}, names), do: names

  defp collect_names(%{name: name} = entity, names) do
    entity
    |> Map.drop([:name, :__struct__])
    |> Map.values()
    |> collect_names(MapSet.put(names, name))
  end

  defp collect_names(entity, names) when is_map(entity),
    do: entity |> Map.delete(:__struct__) |> Map.values() |> collect_names(names)

  defp collect_names(list, names) when is_list(list),
    do: Enum.reduce(list, names, &collect_names/2)

  defp collect_names(_, names), do: names
end
