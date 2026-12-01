# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.TransformersTest do
  use ExUnit.Case, async: true

  alias Spark.Error.DslError

  describe "a component's model reference" do
    test "naming no declared model fails to compile" do
      error = compile_error(model: "codec BB.Inference.Test.FakeCodec", reference: ":nope")

      assert error =~ ":model names the model :nope, but this robot declares"
      assert error =~ "Declared models: [:doubler]"
      assert error =~ "controllers -> controller -> user"
    end

    test "naming a model whose codec performs another task fails to compile" do
      error = compile_error(model: "codec BB.Inference.Test.OtherTaskCodec")

      assert error =~ "whose codec BB.Inference.Test.OtherTaskCodec"
      assert error =~ "performs :pose_estimation, but it needs a model performing :doubling"
    end

    test "naming a model of the right task compiles" do
      assert compile(model: "codec BB.Inference.Test.FakeCodec")
    end

    test "is checked inside the topology too" do
      error =
        compile_error(
          model: "codec BB.Inference.Test.OtherTaskCodec",
          components: """
          topology do
            link :base do
              sensor :camera, BB.Inference.Test.Sensor do
                estimator :reader, {BB.Inference.Test.Reader, model: :doubler}
              end
            end
          end
          """
        )

      assert error =~ "topology -> link -> base -> sensor -> camera -> estimator -> reader"
    end
  end

  describe "a model" do
    test "named like another component fails to compile, at the model" do
      error =
        compile_error(
          name: ":base",
          reference: ":base",
          model: "codec BB.Inference.Test.FakeCodec"
        )

      assert error =~ "inference -> model -> base"
      assert error =~ "has the same name as another component"
    end

    test "fetched from a URL without a sha256 fails to compile" do
      error =
        compile_error(
          model: """
          codec BB.Inference.Test.FakeCodec
          """,
          source: "https://example.com/model.onnx"
        )

      assert error =~ "is fetched from a URL but declares no\n`sha256`"
    end

    test "with a malformed sha256 fails to compile" do
      error = compile_error(model: ~s(codec BB.Inference.Test.FakeCodec\nsha256 "abc"))
      assert error =~ "expected 64 hexadecimal characters"
    end

    test "from an archive without a member fails to compile" do
      error =
        compile_error(
          model: "codec BB.Inference.Test.FakeCodec",
          source: "test/fixtures/models.zip"
        )

      assert error =~ "Declare\n`archive_member`"
    end

    test "with a member of something that isn't an archive fails to compile" do
      error =
        compile_error(model: ~s(codec BB.Inference.Test.FakeCodec\narchive_member "model.bin"))

      assert error =~ "declares `archive_member`, but its\nsource isn't an archive"
    end

    test "with codec options its codec doesn't accept fails to compile" do
      error = compile_error(model: "codec {BB.Inference.Test.FakeCodec, offset: :lots}")

      assert error =~ "codec options are invalid for\nBB.Inference.Test.FakeCodec"
      assert error =~ "offset"
    end

    test "can't be mocked in simulation" do
      error = compile_error(model: "codec BB.Inference.Test.FakeCodec\nsimulation :mock")
      assert error =~ "simulation"
    end
  end

  defp compile(opts) do
    [{module, _binary} | _] = Code.compile_string(robot(opts))
    module
  end

  defp compile_error(opts) do
    error = assert_raise DslError, fn -> compile(opts) end
    Exception.message(error)
  end

  defp robot(opts) do
    name = Keyword.get(opts, :name, ":doubler")
    reference = Keyword.get(opts, :reference, ":doubler")
    source = Keyword.get(opts, :source, "test/fixtures/model.bin")

    components =
      Keyword.get(opts, :components, """
      controllers do
        controller :user, {BB.Inference.Test.Doubler, model: #{reference}}
      end

      topology do
        link :base
      end
      """)

    """
    defmodule BB.Inference.TransformersTest.Robot#{System.unique_integer([:positive])} do
      use BB, extensions: [BB.Inference]

      inference do
        model #{name} do
          runtime BB.Inference.Test.FakeRuntime
          source #{inspect(source)}
          #{opts[:model]}
        end
      end

      #{components}
    end
    """
  end
end
