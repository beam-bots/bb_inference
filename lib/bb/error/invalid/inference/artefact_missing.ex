# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Error.Invalid.Inference.ArtefactMissing do
  @moduledoc """
  A model's artefact isn't where the build should have put it.

  The `:bb_inference` compiler places artefacts in the application's `priv`
  at build time. A download that failed is a warning, not a build failure,
  so a build can succeed without one; this is where that shows up.
  """
  use BB.Error,
    class: :invalid,
    fields: [:model, :artefact_path, :source]

  @type t :: %__MODULE__{model: atom(), artefact_path: Path.t() | nil, source: String.t()}

  defimpl BB.Error.Severity do
    def severity(_), do: :error
  end

  def message(%{artefact_path: nil} = error) do
    "Model #{inspect(error.model)} has no artefact: its robot isn't part of an application, " <>
      "so nothing was placed for it, and its source #{inspect(error.source)} is not a local file."
  end

  def message(error) do
    "Model #{inspect(error.model)} has no artefact at #{error.artefact_path}. The build fetches it " <>
      "from #{error.source}; check `mix compile` for a bb_inference warning, and that " <>
      "`:bb_inference` is in the project's `compilers`."
  end
end
