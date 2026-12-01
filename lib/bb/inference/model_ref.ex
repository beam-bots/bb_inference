# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.ModelRef do
  @moduledoc """
  The option type behind `BB.Inference.model_ref/1`.

  Option validation only sees the value, so this only checks it is a name.
  That the robot declares the model, and that its codec performs the task the
  option asks for, is checked against the whole robot by
  `BB.Inference.Transformers.ValidateModelReferences` when the robot compiles.
  """

  @doc false
  @spec validate(term(), atom()) :: {:ok, atom()} | {:error, String.t()}
  def validate(name, _task) when is_atom(name) and not is_nil(name), do: {:ok, name}

  def validate(other, task),
    do: {:error, "expected the name of a #{task} model, got: #{inspect(other)}"}
end
