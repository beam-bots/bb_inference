# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule Mix.Tasks.Compile.BbInference do
  @shortdoc "Fetches the model artefacts declared with BB.Inference into priv"
  @moduledoc """
  Places every model artefact declared by a robot in this project under
  `priv/bb_inference`, so it is part of the build and of any release.

  Add it after the Elixir compiler, since it reads the compiled robots:

      compilers: Mix.compilers() ++ [:bb_inference]

  `mix bb_inference.install` does that for you.

  It finds robots by reading a persisted attribute from each `.beam` file in
  the project's compile path, without loading the modules.

  URLs are downloaded into a cache outside the project: the directory named
  by `BB_INFERENCE_CACHE_DIR`, or the user cache directory
  (`~/.cache/bb_inference` on Linux). See `BB.Inference.Artefact.Placement`
  for what is cached and when a build warns or fails.

  A failed download is a warning, and is retried on every build until it
  succeeds. `--warnings-as-errors` does not turn it into an error.
  """

  use Mix.Task.Compiler

  alias BB.Inference.Artefact.Placement
  alias BB.Inference.Transformers.AddModelControllers
  alias Mix.Task.Compiler.Diagnostic

  @manifest "compile.bb_inference"

  @impl Mix.Task.Compiler
  def run(_args) do
    priv_dir = Path.expand("priv")
    manifest = read_manifest()

    {diagnostics, new_manifest} =
      Placement.place_all(artefacts(Mix.Project.compile_path()),
        priv_dir: priv_dir,
        cache_dir: cache_dir(),
        manifest: manifest,
        info: &Mix.shell().info("bb_inference: " <> &1)
      )

    write_manifest(new_manifest)
    if new_manifest != manifest and new_manifest != %{}, do: Mix.Project.build_structure()

    diagnostics = Enum.map(diagnostics, &diagnostic/1)
    Enum.each(diagnostics, &print/1)

    cond do
      Enum.any?(diagnostics, &(&1.severity == :error)) -> {:error, diagnostics}
      new_manifest == manifest and diagnostics == [] -> {:noop, []}
      true -> {:ok, diagnostics}
    end
  end

  @impl Mix.Task.Compiler
  def manifests, do: [manifest_path()]

  @impl Mix.Task.Compiler
  def clean do
    read_manifest() |> Map.keys() |> Enum.each(&File.rm/1)
    File.rm(manifest_path())
  end

  @doc false
  @spec artefacts(Path.t()) :: [{module(), Placement.artefact()}]
  def artefacts(compile_path) do
    attribute = AddModelControllers.attribute()

    for beam <- compile_path |> Path.join("*.beam") |> Path.wildcard(),
        {:ok, {module, [attributes: attributes]}} <-
          [:beam_lib.chunks(String.to_charlist(beam), [:attributes])],
        artefacts <- Keyword.get_values(attributes, attribute),
        artefact <- List.wrap(artefacts),
        do: {module, artefact}
  end

  @doc false
  @spec cache_dir() :: Path.t()
  def cache_dir do
    System.get_env("BB_INFERENCE_CACHE_DIR") ||
      to_string(:filename.basedir(:user_cache, ~c"bb_inference"))
  end

  defp manifest_path, do: Path.join(Mix.Project.manifest_path(), @manifest)

  defp read_manifest do
    with {:ok, binary} <- File.read(manifest_path()),
         %{} = manifest <- safe_binary_to_term(binary) do
      manifest
    else
      _ -> %{}
    end
  end

  defp safe_binary_to_term(binary) do
    :erlang.binary_to_term(binary)
  rescue
    ArgumentError -> nil
  end

  defp write_manifest(manifest) do
    path = manifest_path()
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(manifest))
  end

  defp diagnostic({severity, message}) do
    %Diagnostic{
      compiler_name: "bb_inference",
      file: Path.absname("mix.exs"),
      severity: severity,
      position: 0,
      message: message
    }
  end

  defp print(%Diagnostic{severity: :warning, message: message}),
    do: Mix.shell().error([:yellow, "warning: ", :reset, "bb_inference: ", message])

  defp print(%Diagnostic{severity: :error, message: message}),
    do: Mix.shell().error([:red, "error: ", :reset, "bb_inference: ", message])
end
