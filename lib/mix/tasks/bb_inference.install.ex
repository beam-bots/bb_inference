# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.BbInference.Install do
    @shortdoc "Installs BB.Inference into a robot"
    @moduledoc """
    #{@shortdoc}

    - Adds `BB.Inference` to the robot's `use BB, extensions: [...]`.
    - Adds the `:bb_inference` compiler after the project's others, so every
      build fetches the robot's model artefacts into `priv/bb_inference`.
    - Ignores `priv/bb_inference/` in `.gitignore`, since it is rebuilt from
      the declarations.

    Running it again changes nothing.

    ## Example

    ```bash
    mix igniter.install bb_inference
    mix igniter.install bb_inference --robot MyRobot.Robot
    ```
    """

    use Igniter.Mix.Task

    alias Igniter.Code.Common
    alias Igniter.Code.Function
    alias Igniter.Code.List, as: CodeList
    alias Igniter.Project.Formatter
    alias Igniter.Project.MixProject

    @ignore "/priv/bb_inference/"

    @impl Igniter.Mix.Task
    def info(_argv, _parent) do
      %Igniter.Mix.Task.Info{
        schema: [robot: :string],
        aliases: [r: :robot]
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      robot = BB.Igniter.robot_module(igniter)

      igniter
      |> Formatter.import_dep(:bb_inference)
      |> Spark.Igniter.add_extension(robot, BB, :extensions, BB.Inference)
      |> MixProject.update(:project, [:compilers], &add_compiler/1)
      |> Igniter.create_or_update_file(".gitignore", @ignore <> "\n", &ignore_artefacts/1)
    end

    defp add_compiler(nil), do: {:ok, {:code, quote(do: Mix.compilers() ++ [:bb_inference])}}

    defp add_compiler(zipper) do
      cond do
        includes_compiler?(zipper) ->
          {:ok, zipper}

        CodeList.list?(zipper) ->
          CodeList.append_to_list(zipper, :bb_inference)

        true ->
          append_to_concatenation(zipper)
      end
    end

    defp append_to_concatenation(zipper) do
      with {:ok, operator} <- Function.move_to_function_call(zipper, :++, 2),
           {:ok, list} <- Function.move_to_nth_argument(operator, 1) do
        if includes_compiler?(list),
          do: {:ok, list},
          else: CodeList.append_to_list(list, :bb_inference)
      else
        _ -> {:warning, "Add :bb_inference to the end of `compilers:` in mix.exs by hand."}
      end
    end

    defp includes_compiler?(zipper) do
      CodeList.list?(zipper) and
        CodeList.find_list_item_index(zipper, &Common.nodes_equal?(&1, :bb_inference)) != nil
    end

    defp ignore_artefacts(source) do
      content = Rewrite.Source.get(source, :content)

      if String.contains?(content, @ignore) do
        source
      else
        Rewrite.Source.update(
          source,
          :content,
          String.trim_trailing(content) <> "\n" <> @ignore <> "\n"
        )
      end
    end
  end
else
  defmodule Mix.Tasks.BbInference.Install do
    @shortdoc "Installs BB.Inference into a robot"
    @moduledoc false
    use Mix.Task

    def run(_argv) do
      Mix.shell().error("""
      The bb_inference.install task requires igniter.

          mix igniter.install bb_inference
      """)

      exit({:shutdown, 1})
    end
  end
end
