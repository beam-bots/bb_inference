# SPDX-FileCopyrightText: 2026 James Harton
#
# SPDX-License-Identifier: Apache-2.0

spark_locals_without_parens = [
  archive_member: 1,
  codec: 1,
  labels: 1,
  model: 1,
  model: 2,
  runtime: 1,
  sha256: 1,
  simulation: 1,
  source: 1
]

[
  import_deps: [:bb, :spark],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  locals_without_parens: spark_locals_without_parens,
  export: [
    locals_without_parens: spark_locals_without_parens
  ]
]
