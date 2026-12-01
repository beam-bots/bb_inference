# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Artefact.PlacementTest do
  use ExUnit.Case, async: true

  alias BB.Inference.Artefact.Placement

  @moduletag :tmp_dir

  @contents "model bytes"
  @sha256 :sha256 |> :crypto.hash(@contents) |> Base.encode16(case: :lower)

  setup %{tmp_dir: tmp_dir} do
    served = Path.join(tmp_dir, "served")
    File.mkdir_p!(served)
    File.write!(Path.join(served, "model.onnx"), @contents)

    {:ok, _} = Application.ensure_all_started(:inets)

    {:ok, httpd} =
      :inets.start(:httpd,
        port: 0,
        server_name: ~c"placement-test",
        server_root: String.to_charlist(tmp_dir),
        document_root: String.to_charlist(served),
        bind_address: {127, 0, 0, 1}
      )

    on_exit(fn -> :inets.stop(:httpd, httpd) end)
    port = :httpd.info(httpd)[:port]

    test = self()

    opts = [
      priv_dir: Path.join(tmp_dir, "priv"),
      cache_dir: Path.join(tmp_dir, "cache"),
      manifest: %{},
      info: &send(test, {:info, &1})
    ]

    %{base_url: "http://127.0.0.1:#{port}", served: served, opts: opts}
  end

  describe "a URL source" do
    test "is downloaded, verified and placed", %{base_url: base_url, opts: opts} do
      {[], manifest} = place(artefact("#{base_url}/model.onnx", sha256: @sha256), opts)

      assert File.read!(placed(opts)) == @contents
      assert Map.keys(manifest) == [placed(opts)]
      assert_received {:info, "downloading " <> _}
      assert_received {:info, "placed " <> _}
    end

    test "is placed again from the cache when the server no longer has it", context do
      %{base_url: base_url, served: served, opts: opts} = context
      artefact = artefact("#{base_url}/model.onnx", sha256: @sha256)
      {[], _manifest} = place(artefact, opts)

      File.rm!(Path.join(served, "model.onnx"))
      File.rm!(placed(opts))

      assert {[], _manifest} = place(artefact, opts)
      assert File.read!(placed(opts)) == @contents
    end

    test "that fails to download is a warning, every build, and nothing is recorded", context do
      %{base_url: base_url, opts: opts} = context
      artefact = artefact("#{base_url}/missing.onnx", sha256: @sha256)

      assert {[{:warning, message}], manifest} = place(artefact, opts)
      assert message =~ "Robot model :detector: downloading #{base_url}/missing.onnx failed"
      assert message =~ "HTTP 404"
      assert manifest == %{}

      assert {[{:warning, _message}], %{}} =
               place(artefact, Keyword.put(opts, :manifest, manifest))

      refute File.exists?(placed(opts))
    end

    test "that doesn't match its sha256 is an error, and is deleted from the cache", context do
      %{base_url: base_url, opts: opts} = context
      wrong = String.duplicate("0", 64)

      assert {[{:error, message}], %{}} =
               place(artefact("#{base_url}/model.onnx", sha256: wrong), opts)

      assert message =~ "SHA-256 mismatch"
      assert message =~ "declared #{wrong}, got #{@sha256}"
      assert message =~ "deleted from the cache"

      refute File.exists?(placed(opts))

      assert opts |> Keyword.fetch!(:cache_dir) |> Path.join("downloads/*") |> Path.wildcard() ==
               []
    end
  end

  describe "an archive source" do
    test "places the declared member of a zip", %{served: served, base_url: base_url, opts: opts} do
      zip(served, "models.zip", [{"nested/model.onnx", @contents}, {"labels.txt", "a\nb\n"}])

      artefact =
        artefact("#{base_url}/models.zip", sha256: @sha256, archive_member: "nested/model.onnx")

      assert {[], _manifest} = place(artefact, opts)
      assert File.read!(placed(opts)) == @contents
    end

    test "places the declared member of a gzipped tarball", %{tmp_dir: tmp_dir, opts: opts} do
      archive = Path.join(tmp_dir, "models.tar.gz")

      :ok =
        :erl_tar.create(
          String.to_charlist(archive),
          [{~c"dir/model.onnx", @contents}],
          [:compressed]
        )

      artefact = artefact(archive, sha256: @sha256, archive_member: "dir/model.onnx")

      assert {[], _manifest} = place(artefact, opts)
      assert File.read!(placed(opts)) == @contents
    end

    test "without the member is an error", %{served: served, base_url: base_url, opts: opts} do
      zip(served, "models.zip", [{"labels.txt", "a\n"}])

      artefact = artefact("#{base_url}/models.zip", sha256: @sha256, archive_member: "model.onnx")

      assert {[{:error, message}], %{}} = place(artefact, opts)
      assert message =~ "has no member model.onnx"
    end
  end

  describe "a local source" do
    test "that doesn't exist is an error", %{tmp_dir: tmp_dir, opts: opts} do
      assert {[{:error, message}], %{}} = place(artefact(Path.join(tmp_dir, "absent.onnx")), opts)
      assert message =~ "does not exist"
    end

    test "is placed again when it changes", %{tmp_dir: tmp_dir, opts: opts} do
      source = Path.join(tmp_dir, "local.onnx")
      File.write!(source, "first")
      {[], manifest} = place(artefact(source), opts)

      File.write!(source, "second, longer")
      {[], _manifest} = place(artefact(source), Keyword.put(opts, :manifest, manifest))

      assert File.read!(placed(opts)) == "second, longer"
    end
  end

  describe "the manifest" do
    test "skips an unchanged artefact without hashing it again", %{tmp_dir: tmp_dir, opts: opts} do
      source = Path.join(tmp_dir, "local.onnx")
      File.write!(source, @contents)
      {[], manifest} = place(artefact(source, sha256: @sha256), opts)
      assert_received {:info, "placed " <> _}

      assert {[], ^manifest} =
               place(artefact(source, sha256: @sha256), Keyword.put(opts, :manifest, manifest))

      refute_received {:info, _}
    end

    test "places an artefact again when the placed file has gone", %{tmp_dir: tmp_dir, opts: opts} do
      source = Path.join(tmp_dir, "local.onnx")
      File.write!(source, @contents)
      {[], manifest} = place(artefact(source), opts)

      File.rm!(placed(opts))
      {[], _manifest} = place(artefact(source), Keyword.put(opts, :manifest, manifest))

      assert File.read!(placed(opts)) == @contents
    end

    test "removes artefacts no longer declared", %{tmp_dir: tmp_dir, opts: opts} do
      source = Path.join(tmp_dir, "local.onnx")
      File.write!(source, @contents)
      {[], manifest} = place(artefact(source), opts)

      assert {[], %{}} = Placement.place_all([], Keyword.put(opts, :manifest, manifest))
      refute File.exists?(placed(opts))
    end
  end

  defp place(artefact, opts), do: Placement.place_all([{Robot, artefact}], opts)

  defp placed(opts),
    do: Path.join(Keyword.fetch!(opts, :priv_dir), "bb_inference/Robot/detector.onnx")

  defp artefact(source, opts \\ []) do
    %{
      model: :detector,
      source: source,
      archive_member: Keyword.get(opts, :archive_member),
      sha256: Keyword.get(opts, :sha256),
      path: "bb_inference/Robot/detector.onnx"
    }
  end

  defp zip(directory, name, entries) do
    files = for {path, contents} <- entries, do: {String.to_charlist(path), contents}

    {:ok, _} =
      :zip.create(String.to_charlist(Path.join(directory, name)), files,
        cwd: String.to_charlist(directory)
      )
  end
end
