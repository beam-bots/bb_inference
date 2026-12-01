<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# Error Types Reference

Structured error types defined by `bb_inference`. Each is a `BB.Error` and
implements the `BB.Error.Severity` protocol. Severity levels and the other
error classes are described in `bb`'s
[error types reference](https://hexdocs.pm/bb/error-types.html).

Load failures — `ArtefactMissing`, `LoadFailed` and `CodecMismatch` — are
raised in the model's process. It reports them through
`BB.Safety.report_error/3`, which publishes a `BB.Safety.HardwareError` on
`[:safety, :error]` with the error as its `error` field, logs the message, and
stops. See [How a model runs](../topics/how-a-model-runs.md).

`ModelNotRunning` and `ModelUnavailable` are returned to the caller of
`BB.Inference.loaded_model/2`, `BB.Inference.describe/2`,
`BB.Inference.run/4` or `BB.Inference.infer/4`.

Errors in a robot's declaration are not on this list: they are
`Spark.Error.DslError`s raised when the robot compiles. Errors placing
artefacts are Mix compiler diagnostics.

## Invalid Errors

**Class:** `:invalid`

### ArtefactMissing

A model's artefact isn't where the build should have placed it. Usually a
download that failed — a warning at build time — or a project without
`:bb_inference` in its `compilers`.

**Module:** `BB.Error.Invalid.Inference.ArtefactMissing`

**Raised:** when the model loads.

**Fields:**

| Field | Type | Description |
|-------|------|-------------|
| `model` | `atom` | The model's name |
| `artefact_path` | `Path.t \| nil` | Where the artefact was looked for; `nil` when the robot isn't part of an application |
| `source` | `string` | The model's declared `source` |

**Severity:** `:error`

When `artefact_path` is `nil`, the robot was compiled outside an
application — in a script, say — so nothing was placed for it. A local
`source` that isn't an archive is then used where it is, and this error
means that file doesn't exist either.

### CodecMismatch

A model's codec doesn't fit the artefact the runtime loaded: the codec's
`fit/2` returned an error for the runtime's description.

**Module:** `BB.Error.Invalid.Inference.CodecMismatch`

**Raised:** when the model loads, after the runtime has loaded the artefact.
The runtime's `unload/1`, if defined, is called before the process stops.

**Fields:**

| Field | Type | Description |
|-------|------|-------------|
| `model` | `atom` | The model's name |
| `codec` | `module` | The codec module |
| `expected` | `string` | The codec's account of what it needs |
| `found` | `string` | A summary of the runtime's description, from `BB.Inference.Description.summary/1` |

**Severity:** `:error`

The message is `"<codec> does not fit model <model>. Expected: <expected>.
Found: <found>."`, where `found` reads like
`inputs images {1, 3, 416, 416} f32; outputs output {1, 3549, 85} f32`.
In `found`, a dynamic dimension is `?`, a shape or type the runtime couldn't
report is `(shape unknown)` or `(type unknown)`, and a quantised tensor is
marked `quantised`.

### LoadFailed

A model's runtime could not load its artefact: `load/2` returned an error.

**Module:** `BB.Error.Invalid.Inference.LoadFailed`

**Raised:** when the model loads.

**Fields:**

| Field | Type | Description |
|-------|------|-------------|
| `model` | `atom` | The model's name |
| `runtime` | `module` | The runtime module |
| `reason` | `term` | What the runtime returned from `load/2` |

**Severity:** `:error`

## State Errors

**Class:** `:state`

### ModelNotRunning

A component asked for a model that no process is running.

**Module:** `BB.Error.State.Inference.ModelNotRunning`

**Returned by:** `BB.Inference.loaded_model/2` and `BB.Inference.describe/2`.

**Fields:**

| Field | Type | Description |
|-------|------|-------------|
| `robot` | `module` | The robot module |
| `model` | `atom` | The model's name |
| `simulation` | `atom \| nil` | The robot's simulation mode, or `nil` outside simulation |

**Severity:** `:error`

In simulation this is the default: models are omitted unless declared with
`simulation :start`, and the message says so. Outside simulation the model's
process has stopped, usually because it failed to load and the topology
supervisor gave up restarting it.

### ModelUnavailable

A call to a model's process didn't return: the process stopped while the
call was waiting, or didn't answer within the call's timeout.

**Module:** `BB.Error.State.Inference.ModelUnavailable`

**Returned by:** `BB.Inference.loaded_model/2`, `BB.Inference.describe/2`,
`BB.Inference.run/4` and `BB.Inference.infer/4`.

**Fields:**

| Field | Type | Description |
|-------|------|-------------|
| `robot` | `module` | The robot module |
| `model` | `atom` | The model's name |
| `reason` | `term` | The exit reason of the call |

**Severity:** `:error`

A component waiting in `loaded_model/2` for a model that then fails to load
gets this error, and its message includes the load failure's own message.
`run/4` and `infer/4` time out after five seconds unless given a timeout;
`loaded_model/2` waits indefinitely.

## Runtime errors

`BB.Inference.run/4` and `BB.Inference.infer/4` also return whatever the
runtime returns from `run/2`, and `infer/4` whatever the codec returns from
`encode/2` or `decode/3`, unchanged. A runtime that raises in `run/2` has its
exception returned as `{:error, exception}`. See the runtime's and codec's
documentation for those errors.
