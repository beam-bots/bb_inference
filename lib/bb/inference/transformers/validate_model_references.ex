# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Transformers.ValidateModelReferences do
  @moduledoc """
  Checks that every component option typed with `BB.Inference.model_ref/1`
  names a model this robot declares, and that the model's codec performs the
  task the option asks for.

  A transformer rather than a verifier, so that a wrong reference fails the
  build: Spark reports verifier errors as warnings and compiles the module
  anyway.
  """

  use Spark.Dsl.Transformer

  alias BB.Dsl.ChildSpecOptions
  alias BB.Inference.ModelRef
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  @impl true
  def after?(BB.Inference.Transformers.AddModelControllers), do: true
  def after?(_), do: false

  @impl true
  def before?(BB.Dsl.RobotTransformer), do: true
  def before?(_), do: false

  @impl true
  def transform(dsl) do
    robot = Transformer.get_persisted(dsl, :module)

    models =
      dsl
      |> Transformer.get_entities([:inference])
      |> Map.new(fn model -> {model.name, codec_task(model.codec)} end)

    [[:sensors], [:controllers], [:topology]]
    |> Enum.flat_map(fn path -> dsl |> Transformer.get_entities(path) |> components(path) end)
    |> Enum.flat_map(&references/1)
    |> Enum.find_value({:ok, dsl}, &check(&1, models, robot))
  end

  defp check({path, key, name, task}, models, robot) do
    case Map.fetch(models, name) do
      {:ok, {_codec, ^task}} ->
        nil

      {:ok, {codec, other}} ->
        error(robot, path, """
        #{inspect(key)} names the model #{inspect(name)}, whose codec #{inspect(codec)}
        performs #{inspect(other)}, but it needs a model performing #{inspect(task)}.
        """)

      :error ->
        error(robot, path, """
        #{inspect(key)} names the model #{inspect(name)}, but this robot declares
        no such model. Declared models: #{inspect(models |> Map.keys() |> Enum.sort())}.
        """)
    end
  end

  defp error(robot, path, message),
    do: {:error, DslError.exception(module: robot, path: path, message: message)}

  defp codec_task({codec, _opts}), do: {codec, codec.task()}
  defp codec_task(codec), do: {codec, codec.task()}

  defp references({path, child_spec}) do
    {module, opts} = ChildSpecOptions.module_and_options(child_spec)

    for {key, spec} <- schema_keys(module),
        {:custom, ModelRef, :validate, [task]} <- [spec[:type]],
        name = Keyword.get(opts, key),
        is_atom(name) and not is_nil(name),
        do: {path, key, name, task}
  end

  defp schema_keys(module) do
    with {:module, ^module} <- Code.ensure_compiled(module),
         true <- function_exported?(module, :options_schema, 0) do
      case module.options_schema() do
        %Spark.Options{schema: schema} -> schema
        schema when is_list(schema) -> schema
      end
    else
      _ -> []
    end
  end

  # Every entity with a child spec, at its DSL path:
  # `[:topology, :link, :base, :sensor, :camera, :estimator, :objects]`.
  defp components(entities, path) when is_list(entities),
    do: Enum.flat_map(entities, &components(&1, path))

  defp components(%{__struct__: struct, name: name} = entity, path) when is_atom(name) do
    path = path ++ [entity_type(struct), name]

    own =
      case Map.get(entity, :child_spec) do
        nil -> []
        child_spec -> [{path, child_spec}]
      end

    nested =
      entity
      |> Map.from_struct()
      |> Map.values()
      |> Enum.flat_map(&nested_components(&1, path))

    own ++ nested
  end

  defp components(_other, _path), do: []

  defp nested_components(list, path) when is_list(list), do: components(list, path)
  defp nested_components(%{__struct__: _} = entity, path), do: components(entity, path)
  defp nested_components(_other, _path), do: []

  defp entity_type(struct),
    do: struct |> Module.split() |> List.last() |> Macro.underscore() |> String.to_atom()
end
