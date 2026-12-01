# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

defmodule BB.Inference.LoadedModel do
  @moduledoc """
  A model that has loaded and whose codec fits it, as
  `BB.Inference.loaded_model/2` returns it.

  Everything a component needs to run inference through
  `BB.Inference.infer/4`. It holds no runtime handle; the model itself stays
  in its own process.
  """

  alias BB.Inference.Description

  defstruct [:name, :description, :codec, :codec_state, labels: []]

  @type t :: %__MODULE__{
          name: atom(),
          description: Description.t(),
          codec: module(),
          codec_state: term(),
          labels: [String.t()]
        }
end
