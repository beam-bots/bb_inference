<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# AGENTS.md

Guidance for coding agents working on `bb_inference`.

## What this package is

A Spark extension that lets a robot declare machine-learning models, a
runtime contract that execution backends implement in their own packages,
a codec contract that task packages build on, and a Mix compiler that
fetches artefacts at build time. It has no camera or OpenCV dependencies,
so that a non-vision model doesn't drag them in; the image-preparation
contract and its Nx implementation are pure Nx (`nx_image`).

| Package | Role |
|---|---|
| `bb_inference` | This: DSL, contracts, image-preparation contract, model controller, build-time fetch |
| `bb_inference_opencv`, `bb_inference_tflite` | One `BB.Inference.Runtime` each, each preparing images its own way |
| `bb_estimator_object_detection` | The `:object_detection` task: estimator, brandless codec |
| `bb_estimator_yolo` | YOLO codecs |

## Architecture

```
lib/bb/inference.ex                          # The extension, and the public API
lib/bb/inference/
├── dsl/model.ex                             # The `model` entity's struct
├── transformers/
│   ├── add_model_controllers.ex             # Checks models, lowers them to controllers, persists the artefact list
│   └── validate_model_references.ex         # Checks components' model_ref options
├── model_controller.ex                      # The controller every model becomes
├── runtime.ex, model_codec.ex               # The two behaviours
├── description.ex, description/tensor.ex    # What a runtime reports
├── quantisation.ex                          # Scale/zero point, and lazy dequantising reads
├── image.ex                                 # Image input spec, transform, frame layout; prepare/2 asks the runtime
├── image/nx.ex                              # Image preparation in Nx, for runtimes without their own
├── test/scripted_runtime.ex                 # A shipped fake runtime for other packages' tests
├── loaded_model.ex                          # What a component gets from the model's process
├── model_ref.ex                             # The option type behind model_ref/1
├── artefact.ex                              # Where artefacts live
└── artefact/placement.ex                    # Download, cache, extract, verify, place
lib/mix/tasks/
├── compile.bb_inference.ex                  # The Mix compiler
└── bb_inference.install.ex                  # The igniter installer
```

## Design decisions worth not re-litigating

- **A model is lowered into a `controller`.** The transformer builds a
  `controller` entity, so core needs no change and a model gets supervision,
  restart budgets and simulation handling for free. The cost is that a model
  shares the component namespace; the transformer checks the name itself so
  a clash is reported at `inference -> model -> name`, against the same names
  `BB.Dsl.UniquenessTransformer` counts.
- **Loading happens in `handle_continue/2`.** Failing in `init/1` aborts the
  whole robot's start. Failing after it lets the robot come up and latch in
  `:error` once the topology restart budget is spent, which is what James
  asked for.
- **A failed load reports, logs one line, and stops with
  `{:shutdown, error}`.** Core's convention (`BB.Safety.report_error/3`) is
  report then crash. A `{:shutdown, _}` exit is still restarted and counted
  by the supervisor, but `GenServer` writes no crash report for it, so the
  log doesn't carry the wrapper's state, which includes the model, its
  labels, and after loading the runtime handle and codec state. A runtime
  that raises in `run/2` is rescued into an error reply for the same reason.
- **No back-off.** A model that keeps failing is loaded about sixteen times
  in a few milliseconds before the robot reaches `:error` (measured against
  bb 0.34.1 with a fake runtime). How to back off is undecided; don't add one
  without asking.
- **The codec belongs to the model, and states the task.** Input conventions
  are a property of the artefact, not of the model family - two YOLOX
  conversions disagree on colour order and normalisation - so swapping
  artefacts must not mean editing every component. There is no `task`
  attribute on `model`; the codec's `task/0` is the single source.
- **The codec is fitted once, in the model's process.** A codec that doesn't
  fit is a load failure, reported with what was expected and what was found.
  Encoding and decoding run in the component's process
  (`BB.Inference.infer/4`), so only the model itself is serialised.
- **Codec options are validated at compile time,** and the model carries
  them forward with defaults applied. The controller doesn't validate again.
- **Model references are checked in a transformer, not a verifier.** Spark
  reports verifier errors as warnings and compiles the module anyway.
- **`run/2` never quantises or dequantises.** Doing either as a separate
  pass over a whole tensor is waste. The runtime reports scale and zero
  point; image inputs are quantised inside `prepare_image/2`, folded into the
  normalisation's affine step, and codecs dequantise only the output values
  they read (`BB.Inference.Quantisation.value/5`).
- **Runtimes prepare images; codecs describe how.** Conventions belong to
  the artefact, so the codec builds the `BB.Inference.Image.Spec`; tools
  belong to where the model runs, so the runtime carries it out
  (`prepare_image/2`). James decided this so runtimes on accelerators can
  use their own image tools. The controller sets `runtime` on the
  `Description` before fitting, which is how a spec knows its runtime; a
  runtime never sets it itself. `layout_frame/3` is shared so every runtime
  resizes and pads alike.
- **`BB.Inference.Image.Nx` assumes a compiled Nx backend.** On the binary
  backend it takes seconds a frame. James's call: nobody runs inference on
  the binary backend. It is a `defn` so EXLA and friends compile it.
- **`describe/1` is partial by design.** Every field a runtime can't report
  is `nil`, and a dynamic dimension is `nil` inside the shape. Outputs are
  ordered, because two outputs can share a shape and type.
- **`simulation` is `:omit` or `:start`, not `:mock`.** `BB.Sim.Controller`
  would answer none of the model's calls, so a component would fail
  obscurely. A component asking for an omitted model gets
  `ModelNotRunning`, which says it is in simulation.
- **The compiler finds robots without loading modules.** The transformer
  persists the artefact list as a module attribute; the compiler reads it
  from each `.beam` with `:beam_lib.chunks/2`. A manifest of what was placed,
  and the placed file's size and mtime, means unchanged artefacts aren't
  hashed again.
- **Download failure is a warning; a checksum mismatch is an error.** A
  mismatched download is deleted from the cache so the next build fetches it
  again. `--warnings-as-errors` doesn't reach a custom compiler, and whether
  it should fail a build on a flaky download is undecided.
- **A URL source must declare `sha256`.** Nothing unverified is placed in a
  build.

## Testing notes

- This package's own test build runs the `:bb_inference` compiler
  (`compilers/1` in `mix.exs`), so the test robots' artefacts in
  `test/support/test_robots.ex` are placed in `priv/` exactly as an
  application's would be.
- `BB.Inference.Test.FakeRuntime` can be gated: `hold/1` makes each load wait
  for the test to `answer/2` it. That is how the load-failure tests make the
  robot reach `:error` without racing it.
- Download tests run a local `:httpd` in the test; they need no network.
- Compile-time failures are tested with `assert_raise Spark.Error.DslError`
  around `Code.compile_string/1`.
- Tests are event-driven: no sleeps, no timed `refute_receive`. To answer a
  load only once a caller's message has arrived, the test traces the
  controller's `receive`s.

## Running things

```bash
BB_VERSION=local mix check --no-retry
BB_VERSION=local mix test
mix spark.formatter && mix spark.cheat_sheets   # after changing the DSL
```

## Licensing headers

Every source file carries an SPDX header - `#` for code, an HTML comment for
Markdown, a `<file>.license` sidecar for anything else. A new file credits
the user you're working for, from `git config user.name`, with the current
year.
