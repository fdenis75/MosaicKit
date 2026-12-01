# ffmpeg cache: a limit that holds, and 48 h expiry

## Intent

The ffmpeg fallback cache reached 44.5 GiB on one Mac (the CLI folder alone 42 GiB, with a 20 GiB
limit) and filled the disk. Converted files should stay reusable, without growing past the limit.

**Goals:** the limit holds when jobs run in parallel; unused files expire; leftovers of crashed runs
are removed.
**Non-goals:** one limit shared by the app, CLI and default folders; cross-process locking; cleanup
while no process is running; new public API.
**Anti-goals:** a job waiting for room; deleting a file that is being read.

## What the code does today (2.0.2)

- 20 GiB per folder, least recently used first, checked only just before a copy starts.
- Parallel copies don't see each other, and `.part` files are neither counted nor ever deleted.
- Files being read are skipped (this process only).

- Preview extracts (`FFmpegExtracts`) are written into the same folder, three at a time per preview,
  and never make room first.

The likely cause of the 42 GiB is parallel jobs. It is not reproduced yet. A job holds its file only
while it runs, but mosaic batches run several jobs at once, and each file in use is protected, so part
of the overshoot may be files that were legitimately in use.

## Approaches

1. **Count work in progress** (chosen): reserve before writing, trim after. No job waits; the limit
   can be exceeded only while the files in use or being written exceed it.
2. **Make jobs wait for room:** stricter, but slower batches, possible stalls, and a special case for
   a file larger than the limit.
3. **One limit for all folders:** 20 GiB instead of 60 in total, but needs lock files between
   processes.

## Design

All in `Sources/Processing/FFmpeg/`.

- **Both writers** (`copyStreams` and the extract encoder) go through the same reserve and trim steps.
  An extract's size is estimated from its bitrate and duration.
- **Reservation:** a copy reserves its expected size (the source size, as today) in one step with the
  eviction that makes room for it. Eviction counts finished files, reservations and stray `.part`
  files, without counting a file being written twice. The reservation ends on publish, failure or
  cancellation.
- **Trim again** after a file is published and when its last lease is released.
- **No gap before the lease:** a published or reused file must not be evictable between being handed
  to a reader and the reader holding it.
- **Expiry:** a file unused for 48 hours is deleted. "Used" is the modification date, which reuse
  already refreshes. Checked on `enable` and on every trim. Held files are skipped.
- **Leftovers:** a `.part` file with a cache name, untouched for 48 hours, is deleted. A newer one may
  belong to another running process.
- **Unchanged:** the 20 GiB default, one folder per client, `clearCache()` semantics, and the rule
  that only files with cache names are ever deleted.

## Tests

Start with a failing test for parallel reservations overshooting the limit. Then: trim after publish
and release, expiry (held and unheld), old and fresh `.part` files, foreign files left alone. These
need no ffmpeg.

## Docs

`FFmpegFallback` doc comments, README "Unreleased", knowledge base (new issue from I-49).

## Release

2.0.3, containing this fix and the `fix/namingAndGradients` work (mesh background, `postID`
removal, approved by the owner as a patch release). Order: that branch merges to `main`, this one is rebased on it, then one tag. Nothing is
merged, pushed or tagged without the owner's approval.

Tessera's `Post ID` template token (`TemplateBuilderView.swift`) needs removing when it moves to
2.0.3. The other branch's `MIGRATING-TO-2.0.3.md` gets a note on this cache change after the rebase.

Before changing code, take a baseline `swift test` of the FFmpeg tests on `main`. Known failures on
the other branch: five label-size cases in `ThumbnailProcessorTests` (also failing at 2.0.2), and
`PreviewExportSmokeTests`, which failed once in a full run and passed alone.

## Left to the builder

How reservations and leases are represented, and where the 48 h constant lives.
