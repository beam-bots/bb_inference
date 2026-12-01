# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.Dsl.Model do
  @moduledoc "A `model` declared in a robot's `inference` section."

  defstruct [
    :__identifier__,
    :__spark_metadata__,
    :archive_member,
    :codec,
    :name,
    :runtime,
    :sha256,
    :source,
    labels: [],
    simulation: :omit
  ]

  @type module_and_options :: module() | {module(), keyword()}

  @type t :: %__MODULE__{
          __identifier__: term(),
          __spark_metadata__: term(),
          archive_member: String.t() | nil,
          codec: module_and_options(),
          labels: [String.t()],
          name: atom(),
          runtime: module_and_options(),
          sha256: String.t() | nil,
          simulation: :omit | :start,
          source: String.t()
        }
end
