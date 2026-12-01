# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule Mix.Tasks.Compile.BbInferenceTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Compile.BbInference

  test "finds every robot's artefacts in the compiled .beam files" do
    artefacts = BbInference.artefacts(Mix.Project.compile_path())

    assert {BB.Inference.Test.Robot,
            %{
              model: :doubler,
              source: "test/fixtures/model.bin",
              archive_member: nil,
              sha256: "d47f9e198e81303969bd933f3e8ded6629ab755dd207412a726d30b5d7595280",
              path: "bb_inference/BB.Inference.Test.Robot/doubler.bin"
            }} in artefacts

    robots = artefacts |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()

    assert robots == [
             BB.Inference.Test.MismatchRobot,
             BB.Inference.Test.MissingArtefactRobot,
             BB.Inference.Test.Robot,
             BB.Inference.Test.SimulatedModelRobot
           ]
  end

  test "the cache directory can be set from the environment" do
    assert BbInference.cache_dir() ==
             System.get_env(
               "BB_INFERENCE_CACHE_DIR",
               to_string(:filename.basedir(:user_cache, ~c"bb_inference"))
             )
  end
end
