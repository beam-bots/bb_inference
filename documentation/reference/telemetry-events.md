<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# Telemetry Events Reference

`bb_inference` emits `:telemetry` span events around inference. Each is a
`:telemetry.span/3`, emitted through `BB.Telemetry.span/3`, so each prefix
produces `[..., :start]`, `[..., :stop]` and, if the work raises,
`[..., :exception]`. See `bb`'s
[telemetry events reference](https://hexdocs.pm/bb/telemetry-events.html)
for the span conventions.

## Inference Events

### `[:bb, :inference, :run]`

Running a model in its process: the call from the caller to the model's
process and back, including any wait while another caller's run finishes.
Emitted by `BB.Inference.run/4`, and so once for every
`BB.Inference.infer/4`.

### `[:bb, :inference, :encode]`

The codec's `encode/2`, in the calling process. Emitted by
`BB.Inference.infer/4`.

### `[:bb, :inference, :decode]`

The codec's `decode/3`, in the calling process. Emitted by
`BB.Inference.infer/4` once the run has succeeded.

## Measurements and Metadata

All three events have the same measurements and metadata.

**Start Measurements:**

| Key | Type | Description |
|-----|------|-------------|
| `monotonic_time` | `integer` | Monotonic time at start |
| `system_time` | `integer` | System time at start |

**Stop and Exception Measurements:**

| Key | Type | Description |
|-----|------|-------------|
| `duration` | `native_time` | Duration of the stage |
| `monotonic_time` | `integer` | Monotonic time at completion |

**Metadata** (start, stop and exception):

| Key | Type | Description |
|-----|------|-------------|
| `robot` | `module` | Robot module |
| `model` | `atom` | Model name |
| `telemetry_span_context` | `reference` | Correlates a start event with its stop or exception |

## Errors Are Stops

A stage that returns `{:error, reason}` ends with a `:stop` event, not an
`:exception`. Only a raise produces `:exception`, and of the three only
`encode` and `decode` can raise in the caller: a runtime that raises in
`run/2` is rescued in the model's process and returned as an error, and a
model process that stops or doesn't answer is returned as a
`BB.Error.State.Inference.ModelUnavailable`.

When `encode/2` returns an error, there is no `run` or `decode` event for
that inference; when the run returns an error, there is no `decode` event.
