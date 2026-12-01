# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule Mix.Tasks.BbInference.InstallTest do
  use ExUnit.Case
  import Igniter.Test

  @moduletag :igniter

  defp project_with_robot do
    test_project()
    |> Igniter.compose_task("bb.install")
    |> apply_igniter!()
  end

  test "adds the extension to the robot" do
    project_with_robot()
    |> Igniter.compose_task("bb_inference.install")
    |> assert_has_patch("lib/test/robot.ex", """
    + |  use BB, extensions: [BB.Inference]
    """)
  end

  test "adds the compiler after the project's others" do
    project_with_robot()
    |> Igniter.compose_task("bb_inference.install")
    |> assert_has_patch("mix.exs", """
    + |      compilers: Mix.compilers() ++ [:bb_inference]
    """)
  end

  test "ignores the placed artefacts" do
    project_with_robot()
    |> Igniter.compose_task("bb_inference.install")
    |> assert_has_patch(".gitignore", """
    + |/priv/bb_inference/
    """)
  end

  test "changes nothing when run a second time" do
    project_with_robot()
    |> Igniter.compose_task("bb_inference.install")
    |> apply_igniter!()
    |> Igniter.compose_task("bb_inference.install")
    |> assert_unchanged()
  end
end
