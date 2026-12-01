<!--
SPDX-FileCopyrightText: 2026 James Harton

SPDX-License-Identifier: Apache-2.0
-->

# Build offline or in CI

Model artefacts are downloaded by `mix compile`. Keep those downloads
somewhere a build can reuse them, so CI doesn't fetch every model on every
run and a machine with no network can still build. This guide assumes your
models are declared as in
[Declare a model artefact](declare-a-model-artefact.md).

## Where downloads are cached

Every URL is downloaded once into a cache outside the project, and every
project and build on the machine that declares the same URL reuses it. The
cache is the directory named by `BB_INFERENCE_CACHE_DIR`, or else the user
cache directory:

| Platform | Default |
|---|---|
| Linux | `~/.cache/bb_inference` (or `$XDG_CACHE_HOME/bb_inference`) |
| macOS | `~/Library/Caches/bb_inference` |

Downloads are kept under `downloads/`, one file per URL, named by the
SHA-256 of the URL. An archive is cached whole and its member extracted
again each time it is placed. Nothing in the cache expires; delete the
directory to empty it.

A build only goes to the network for a URL that isn't in the cache.

## Build without a network

Warm a cache on a machine with a network by building the project there:

```bash
export BB_INFERENCE_CACHE_DIR="$PWD/.model-cache"
mix deps.get
mix compile
```

Copy `.model-cache` to the offline machine and build with
`BB_INFERENCE_CACHE_DIR` pointing at it. Every artefact is placed from the
cache and checked against its `sha256` as usual.

Downloads are keyed by URL, so a cache warmed by any project declaring the
same URLs will do.

## Cache downloads in CI

Point `BB_INFERENCE_CACHE_DIR` inside the workspace and cache that directory
between runs. With GitHub Actions:

```yaml
env:
  BB_INFERENCE_CACHE_DIR: ${{ github.workspace }}/.model-cache

steps:
  - uses: actions/checkout@v4

  - uses: actions/cache@v4
    with:
      path: .model-cache
      key: models-${{ hashFiles('lib/**/*.ex') }}
      restore-keys: models-

  - run: mix deps.get
  - run: mix compile
```

`restore-keys` restores the most recent cache when the key misses, so
changing a source file doesn't mean downloading every model again — only
URLs not already in the restored cache are fetched. The new cache is saved
under the new key.

Add `.model-cache` to `.gitignore`.

## When a download fails

A download that fails — an HTTP error, a refused connection, a timeout — is a
warning, and the build carries on:

```
warning: bb_inference: MyRobot model :detector: downloading https://example.com/model.onnx failed with HTTP 404; it will be retried on the next build
```

Nothing is placed and nothing is recorded, so every later build tries the
download again until it succeeds. If the model's declaration had changed, its
old artefact is removed rather than left in place.

The build itself succeeds. When the robot starts, the model fails to load
with a `BB.Error.Invalid.Inference.ArtefactMissing`, and the robot latches in
`:error`.

`mix compile --warnings-as-errors` does **not** turn this warning into an
error. That flag is applied by Elixir's own compiler and doesn't reach this
one, so a CI job using it still passes. To fail a CI job on a failed
download, check the compiler's output yourself:

```bash
set -o pipefail
mix compile 2>&1 | tee compile.log
if grep -q "warning: bb_inference:" compile.log; then exit 1; fi
```

## When a checksum doesn't match

A downloaded file whose SHA-256 doesn't match the model's `sha256` fails the
build:

```
error: bb_inference: MyRobot model :detector: SHA-256 mismatch for https://example.com/model.onnx: declared 0000000000000000000000000000000000000000000000000000000000000000, got e80bf54a123abc3fdc6ce6c20229def0d384f0357703301a6d30d0b0a30db2bf. The download has been deleted from the cache.
```

The download is deleted from the cache, so the next build fetches it again
rather than failing on the same bytes. Nothing is placed.

A mismatch means the file at the URL isn't the one the `sha256` was taken
from. Either the publisher replaced it — check their release notes before
updating `sha256` — or something between you and them changed it.

A local file that doesn't match its `sha256` fails the build the same way,
without the part about the cache.
