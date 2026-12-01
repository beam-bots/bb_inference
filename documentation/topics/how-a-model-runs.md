<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# How a model runs

A `model` in the `inference` section reads like a new kind of thing on the
robot, but at runtime it isn't one. Each model is lowered into an ordinary
robot-level `controller`, and almost everything about how a model behaves —
when it starts, what happens when it fails, whether it runs in simulation —
follows from that.

## A model is a controller

When the robot compiles, `BB.Inference.Transformers.AddModelControllers`
builds a `controller` entity for every `model`, with the same name, running
`BB.Inference.ModelController`, whose only option is the model declaration
itself. It is listed among the robot's controllers alongside the ones you
declared.

Reusing the controller machinery means `bb` needs no special case for
models. A model gets supervision, restart budgets, registration under its
name and simulation handling the same way every other controller does.

It also means a model shares the robot's component namespace. A model named
`:camera` clashes with a sensor named `:camera`, just as two controllers with
the same name would. The transformer checks this itself, so the compile error
points at `inference -> model -> camera` rather than at a controller you never
wrote.

## Loading happens after start-up

The controller's `init/1` returns at once and the artefact is
loaded in `handle_continue/2`. The rest of the robot starts while a large
model is still being read into memory.

If loading happened in `init/1`, a model that failed to load would abort the
whole robot's start, and there would be nothing running to observe the
failure or recover from it. Loading after `init/1` lets the robot come up
first and handle a bad model the way it handles any other failing component.

A component that asks for the model while it is loading waits for it:
`BB.Inference.loaded_model/2` is a call into the model's process, and the
process doesn't read its mailbox until the load has finished. That is why a
component should ask from its own `handle_continue/2`, not its `init/1`:
waiting in `init/1` holds up the component's supervisor, and with it the rest
of the robot's start-up, for as long as the artefact takes to load.

## When a load fails

A load can fail three ways: the artefact isn't where the build should have
placed it, the runtime can't load it, or the codec doesn't fit what the
runtime describes. Each is a structured error — see the
[error reference](../reference/error-types.md).

The controller handles all three the same way:

1. It reports the error through `BB.Safety.report_error/3`, which publishes a
   `BB.Safety.HardwareError` on `[:safety, :error]`.
2. It logs one line saying which model failed and why.
3. It releases anything the runtime had already loaded, and stops with
   `{:shutdown, error}`.

The supervisor restarts it and the load is tried again. A load failure is
almost always deterministic — the same file, the same runtime, the same
result — so in practice each restart fails the same way. The controller
supervisor's restart budget runs out, it stops and is restarted by the
topology supervisor, and once the topology supervisor's own budget
(`topology_max_restarts` within `topology_max_seconds`) is spent, it stops
too. `BB.Safety` sees the topology go and latches the robot in `:error`. The
registry, PubSub and runtime keep running, so whatever is watching the robot
can still see what happened.

Because the controller supervisor is restarted on the way, a failing model
also restarts the robot's other controllers before the robot reaches
`:error`.

`BB.Safety.force_disarm/1` acknowledges the fault and starts the topology
again, which tries the load again. If the artefact or the runtime has been
fixed in the meantime, the robot recovers; if not, it returns to `:error`.

### No back-off

There is no delay between attempts. A model that keeps failing is loaded
as fast as the supervisors restart it — about sixteen times in a few
milliseconds with the default budgets — and then the robot stops trying.

That is deliberate. A back-off helps when a failure might clear on its own,
like a device that isn't ready yet. A model that won't load is broken until
someone changes something, so retrying slowly would only delay the robot
reaching a state that says so. `:error` plus `force_disarm/1` is the retry
mechanism.

### Why `{:shutdown, error}`

The convention in `bb` is to report an error and then crash. A process that
crashes gets a crash report, and a crash report includes the process's
state. For a model that is the declaration with its labels and codec
options, and once loaded the runtime's handle and the codec's state —
potentially megabytes of log for every attempt.

An exit reason of `{:shutdown, _}` is still restarted and still counted
against the budget, but `GenServer` writes no crash report for it. The one
log line the controller writes is the whole record. For the same reason, a
runtime that raises in `run/2` is rescued and its exception returned as an
error, rather than crashing the model's process.

## Simulation

A model's `simulation` option is `:omit` by default, like every controller.
When the robot starts in simulation the model's process doesn't run, and a
component asking for it gets a `BB.Error.State.Inference.ModelNotRunning`
that says the robot is in simulation and how to change it.

Declare the model `simulation :start` to run it in simulation anyway. That
is the right choice when the runtime only needs the CPU and the artefact —
inference on recorded or synthetic camera frames, for instance. It is the
wrong choice when the runtime needs hardware the simulation doesn't have:
the model will fail to load and the robot will latch in `:error`.

Controllers in `bb` also accept `simulation: :mock`, which starts
`BB.Sim.Controller` in the component's place. A model doesn't offer it. The
mock answers none of a model's calls, so a component would hang or fail
with an error that says nothing about simulation. An omitted model, and the
`ModelNotRunning` error that comes with it, is clearer.

## Where inference runs

Only the model itself runs in the model's process. `BB.Inference.infer/4`
encodes the input with the codec, calls the model's process to run the
tensors, and decodes the outputs, and the encoding and decoding happen in
the calling component's process.

Each model therefore serialises its runs and nothing else. Two components
sharing a model take turns on the runtime, but preparing an image or reading
detections out of an output tensor doesn't make the other wait.

## Related

- [Runtimes, codecs and tasks](runtimes-codecs-and-tasks.md) explains the
  two contracts a model is built from.
- [Error types](../reference/error-types.md) lists each failure and what it
  says.
- `BB.Inference.ModelController` is the controller itself.
