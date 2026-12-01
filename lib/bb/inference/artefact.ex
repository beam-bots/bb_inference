# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Artefact do
  @moduledoc """
  Where a model's artefact lives.

  The `:bb_inference` compiler places each model's artefact at
  `priv/bb_inference/<Robot>/<model><extension>` in the application that
  defines the robot, so it is part of the build and of any release. The
  extension is the artefact's own - from `archive_member` when the source is
  an archive, otherwise from the source.
  """

  alias BB.Error.Invalid.Inference.ArtefactMissing
  alias BB.Inference.Dsl.Model

  @archive_extensions [".zip", ".tar", ".tar.gz", ".tgz"]

  @doc "The artefact's path relative to the application's `priv`."
  @spec relative_path(module(), Model.t()) :: Path.t()
  def relative_path(robot, %Model{name: name} = model) do
    Path.join(["bb_inference", inspect(robot), "#{name}#{extension(model)}"])
  end

  @doc """
  The artefact's absolute path at runtime.

  A robot that isn't part of an application - one compiled in a script, say -
  has nothing placed for it, so a local `source` is used where it is.
  """
  @spec path(module(), Model.t()) :: {:ok, Path.t()} | {:error, ArtefactMissing.t()}
  def path(robot, %Model{} = model) do
    case Application.get_application(robot) do
      nil -> unplaced(model)
      app -> placed(Application.app_dir(app, ["priv", relative_path(robot, model)]), model)
    end
  end

  @doc "Whether `source` is a URL rather than a local path."
  @spec url?(String.t()) :: boolean()
  def url?(source), do: URI.parse(source).scheme in ["http", "https"]

  @doc "The archive format of `source`, judged by its name, or `nil`."
  @spec archive_format(String.t()) :: :zip | :tar | :tar_gz | nil
  def archive_format(source) do
    path = source_path(source)

    Enum.find_value(@archive_extensions, fn extension ->
      if String.ends_with?(path, extension), do: archive_format_for(extension)
    end)
  end

  defp archive_format_for(".zip"), do: :zip
  defp archive_format_for(".tar"), do: :tar
  defp archive_format_for(_gzipped), do: :tar_gz

  defp placed(path, model) do
    if File.regular?(path),
      do: {:ok, path},
      else:
        {:error,
         ArtefactMissing.exception(model: model.name, artefact_path: path, source: model.source)}
  end

  defp unplaced(%Model{source: source, archive_member: nil} = model) do
    if not url?(source) and File.regular?(source),
      do: {:ok, source},
      else:
        {:error, ArtefactMissing.exception(model: model.name, artefact_path: nil, source: source)}
  end

  defp unplaced(model),
    do:
      {:error,
       ArtefactMissing.exception(model: model.name, artefact_path: nil, source: model.source)}

  defp extension(%Model{archive_member: nil, source: source}),
    do: source |> source_path() |> Path.extname()

  defp extension(%Model{archive_member: member}), do: Path.extname(member)

  defp source_path(source) do
    if url?(source), do: URI.parse(source).path || "", else: source
  end
end
