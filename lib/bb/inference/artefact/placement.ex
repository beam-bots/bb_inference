# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Artefact.Placement do
  @moduledoc """
  Fetches model artefacts and places them under a `priv` directory. Used by
  `Mix.Tasks.Compile.BbInference`, which supplies the directories.

  ## The cache

  URL sources are downloaded once into a cache outside the project, keyed by
  the URL's own SHA-256, and reused by every project and every build that
  declares the same URL. An archive is cached whole and the member extracted
  from it each time it is placed.

  ## Outcomes

  - **Placed** - the artefact is in `priv` and, where a `sha256` is declared,
    matches it.
  - **Warning** - the download failed. Nothing is placed and nothing is
    recorded, so the next build tries again.
  - **Error** - the artefact doesn't match its declared `sha256`, the local
    source doesn't exist, or the archive doesn't contain the member. A
    download that doesn't match is deleted from the cache, so the next build
    downloads it again rather than failing on the same bytes.

  ## Not re-hashing

  The manifest records, for each placed artefact, what was declared and the
  size and modification time of the file placed. An artefact whose
  declaration and file are both unchanged is not hashed again.
  """

  @type artefact :: %{
          model: atom(),
          source: String.t(),
          archive_member: String.t() | nil,
          sha256: String.t() | nil,
          path: Path.t()
        }

  @type diagnostic :: {:warning | :error, String.t()}

  @type manifest :: %{Path.t() => term()}

  @type options :: [
          priv_dir: Path.t(),
          cache_dir: Path.t(),
          manifest: manifest(),
          info: (String.t() -> any())
        ]

  alias BB.Inference.Artefact

  @doc """
  Place every artefact, returning what was said about each and the new
  manifest.

  Files under `priv_dir` that the old manifest placed and that no artefact
  now declares are removed.
  """
  @spec place_all([{module(), artefact()}], options()) :: {[diagnostic()], manifest()}
  def place_all(artefacts, opts) do
    priv_dir = Keyword.fetch!(opts, :priv_dir)
    old_manifest = Keyword.fetch!(opts, :manifest)

    {diagnostics, manifest} =
      Enum.reduce(artefacts, {[], %{}}, fn {robot, artefact}, {diagnostics, manifest} ->
        destination = Path.join(priv_dir, artefact.path)

        case place(robot, artefact, destination, Map.get(old_manifest, destination), opts) do
          {:ok, entry} ->
            {diagnostics, Map.put(manifest, destination, entry)}

          {severity, message} ->
            {[
               {severity, "#{inspect(robot)} model #{inspect(artefact.model)}: #{message}"}
               | diagnostics
             ], manifest}
        end
      end)

    old_manifest
    |> Map.keys()
    |> Enum.reject(&Map.has_key?(manifest, &1))
    |> Enum.each(&File.rm/1)

    {Enum.reverse(diagnostics), manifest}
  end

  defp place(robot, artefact, destination, previous, opts) do
    declaration = declaration(artefact)

    if previous == {declaration, stat(destination)} do
      {:ok, previous}
    else
      fetch_and_place(robot, artefact, destination, declaration, opts)
    end
  end

  defp fetch_and_place(robot, artefact, destination, declaration, opts) do
    with {:ok, source_file} <- obtain(artefact, opts),
         {:ok, artefact_file, cleanup} <- extract(source_file, artefact, opts),
         :ok <- verify(artefact_file, artefact, source_file, opts, cleanup) do
      install(artefact_file, destination)
      cleanup.()
      info(opts, "placed #{inspect(robot)} model #{inspect(artefact.model)} at #{destination}")
      {:ok, {declaration, stat(destination)}}
    end
  end

  # What was declared, plus the local source's own stat, so editing a local
  # artefact places it again.
  defp declaration(artefact) do
    local_stat = if Artefact.url?(artefact.source), do: nil, else: stat(artefact.source)
    {artefact.source, artefact.archive_member, artefact.sha256, local_stat}
  end

  defp obtain(%{source: source} = artefact, opts) do
    cond do
      Artefact.url?(source) -> cached_download(source, opts)
      File.regular?(source) -> {:ok, source}
      true -> {:error, "the source #{source} does not exist (model #{inspect(artefact.model)})"}
    end
  end

  defp cached_download(url, opts) do
    cached = download_path(url, opts)

    if File.regular?(cached) do
      {:ok, cached}
    else
      download(url, cached, opts)
    end
  end

  defp download_path(url, opts) do
    key = :sha256 |> :crypto.hash(url) |> Base.encode16(case: :lower)

    Path.join([
      Keyword.fetch!(opts, :cache_dir),
      "downloads",
      key <> Path.extname(URI.parse(url).path || "")
    ])
  end

  defp download(url, cached, opts) do
    File.mkdir_p!(Path.dirname(cached))
    partial = cached <> ".part"
    info(opts, "downloading #{url}")

    {:ok, _} = Application.ensure_all_started([:inets, :ssl])

    http_options = [
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        depth: 4,
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ],
      connect_timeout: 30_000,
      autoredirect: true
    ]

    request = {String.to_charlist(url), [{~c"user-agent", ~c"bb_inference"}]}

    case :httpc.request(:get, request, http_options, stream: String.to_charlist(partial)) do
      {:ok, :saved_to_file} ->
        File.rename!(partial, cached)
        {:ok, cached}

      {:ok, {{_version, status, _reason}, _headers, _body}} ->
        File.rm(partial)

        {:warning,
         "downloading #{url} failed with HTTP #{status}; it will be retried on the next build"}

      {:error, reason} ->
        File.rm(partial)

        {:warning,
         "downloading #{url} failed (#{inspect(reason)}); it will be retried on the next build"}
    end
  end

  defp extract(source_file, %{archive_member: nil}, _opts),
    do: {:ok, source_file, fn -> :ok end}

  defp extract(source_file, %{archive_member: member, source: source}, opts) do
    directory =
      Path.join([
        Keyword.fetch!(opts, :cache_dir),
        "extract",
        Integer.to_string(System.unique_integer([:positive]))
      ])

    File.mkdir_p!(directory)
    cleanup = fn -> File.rm_rf!(directory) end

    case unpack(Artefact.archive_format(source), source_file, member, directory) do
      :ok ->
        extracted = Path.join(directory, member)

        if File.regular?(extracted) do
          {:ok, extracted, cleanup}
        else
          cleanup.()
          {:error, "the archive #{source} has no member #{member}"}
        end

      {:error, reason} ->
        cleanup.()
        {:error, "could not open the archive #{source}: #{inspect(reason)}"}
    end
  end

  defp unpack(:zip, file, member, directory) do
    case :zip.extract(String.to_charlist(file),
           file_list: [String.to_charlist(member)],
           cwd: String.to_charlist(directory)
         ) do
      {:ok, _files} -> :ok
      error -> error
    end
  end

  defp unpack(format, file, member, directory) when format in [:tar, :tar_gz] do
    compression = if format == :tar_gz, do: [:compressed], else: []

    :erl_tar.extract(
      String.to_charlist(file),
      [{:files, [String.to_charlist(member)]}, {:cwd, String.to_charlist(directory)}] ++
        compression
    )
  end

  defp verify(_file, %{sha256: nil}, _source_file, _opts, _cleanup), do: :ok

  defp verify(file, %{sha256: expected} = artefact, source_file, _opts, cleanup) do
    case sha256(file) do
      ^expected ->
        :ok

      actual ->
        cleanup.()
        if Artefact.url?(artefact.source), do: File.rm(source_file)

        {:error,
         "SHA-256 mismatch for #{describe_source(artefact)}: declared #{expected}, got #{actual}" <>
           if(Artefact.url?(artefact.source),
             do: ". The download has been deleted from the cache.",
             else: ""
           )}
    end
  end

  defp describe_source(%{archive_member: nil, source: source}), do: source
  defp describe_source(%{archive_member: member, source: source}), do: "#{member} in #{source}"

  defp install(file, destination) do
    File.mkdir_p!(Path.dirname(destination))
    partial = destination <> ".part"
    File.cp!(file, partial)
    File.rename!(partial, destination)
  end

  defp sha256(path) do
    path
    |> File.stream!(65_536)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  defp stat(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{size: size, mtime: mtime}} -> {size, mtime}
      {:error, _} -> nil
    end
  end

  defp info(opts, message) do
    case Keyword.get(opts, :info) do
      nil -> :ok
      fun -> fun.(message)
    end
  end
end
