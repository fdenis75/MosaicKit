# ffmpeg Cache Limit and Expiry Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep the ffmpeg fallback cache within its size limit under parallel jobs, and delete files unused for 48 hours.

**Architecture:** `FFmpegCache` keeps one lock-protected state (leases and reservations). Writers reserve space before writing and trim after publishing. Readers take a lease *before* asking for a file, so it can never be deleted between being made and being read.

**Tech Stack:** Swift 6.2, `Synchronization.Mutex`, Swift Testing, macOS only for the writers.

**Spec:** `docs/superpowers/specs/2026-12-01-ffmpeg-cache-limit-design.md`

## Global Constraints

- Worktree `~/Dev/00-Worktrees/mk-ffmpeg-cache`, branch `fix/ffmpeg-cache`. Never touch `/Users/francois/Dev/MosaicKit`'s checkout.
- Expiry age: 48 hours (`48 * 60 * 60` s). Default limit stays 20 GiB, one folder per client.
- No new public API. `clearCache()` keeps its meaning. Only files with cache names are ever deleted.
- No job ever waits for room. A file with a lease in this process is never deleted.
- Before the first build or test, check with `mosaickit-4e` that its benchmark has ended.
- Commit locally after each task. No merge, push or tag without the user's OK.
- Delete `.build` in the worktree when the work is finished.

## Review Focus

1. A file in use whose date is older than 48 h: it is kept (Task 1).
2. A `.part` left by a killed run: removed after 48 h, a fresh one kept (Task 1).
3. A file larger than the whole limit: the job proceeds, everything unheld is evicted (Task 2).
4. A source of unknown size (remote, no content length): what is on disk still counts (Task 2).
5. Two processes sharing one folder: `enable` only expires, never evicts by size (Task 3).

---

### Task 1: Expiry and leftovers

**Files:**
- Modify: `Sources/Processing/FFmpeg/FFmpegCache.swift`
- Create: `Tests/MosaicKitTests/FFmpegCacheTests.swift`

**Interfaces:**
- Produces: `static let maximumAge: TimeInterval`; `static func expire(_ directory: URL, now: Date = Date())`; `static func trim(_ directory: URL, maximumBytes: Int64, now: Date = Date())` (expire, then `evict(in:toFit: 0, …)`).

- [ ] **Step 1: Baseline** on the untouched branch.
  Run: `swift test --filter 'TransportStreamSourceTests|FFmpegFallbackTests' 2>&1 | tail -30`
  Record any failures; they are not ours.

- [ ] **Step 2: Write the failing tests**

```swift
import Foundation
import Testing
@testable import MosaicKit

@Suite("ffmpeg cache")
struct FFmpegCacheTests {
    static let old = Date(timeIntervalSinceNow: -49 * 60 * 60)
    static let part = "000000000000000c.\(UUID().uuidString).part.mp4"

    static func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MosaicKitCache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @discardableResult
    static func write(_ name: String, in folder: URL, bytes: Int = 100, date: Date = Date()) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data(count: bytes).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        return file
    }

    static func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    @Test("Files unused for 48 hours are deleted, held and foreign files are not")
    func expiry() throws {
        try Self.withFolder { folder in
            try Self.write("000000000000000a.mp4", in: folder, date: Self.old)
            let held = try Self.write("000000000000000b.mkv", in: folder, date: Self.old)
            try Self.write("000000000000000d.mp4", in: folder)
            try Self.write("holiday.mp4", in: folder, date: Self.old)
            let lease = FFmpegCache.Lease(held)
            FFmpegCache.expire(folder)
            #expect(try Self.names(folder) == ["000000000000000b.mkv", "000000000000000d.mp4", "holiday.mp4"])
            withExtendedLifetime(lease) {}
        }
    }

    @Test("A partial file is deleted only once it is 48 hours old")
    func leftovers() throws {
        try Self.withFolder { folder in
            let stale = "000000000000000e.\(UUID().uuidString).part.mkv"
            try Self.write(stale, in: folder, date: Self.old)
            try Self.write(Self.part, in: folder)
            FFmpegCache.expire(folder)
            #expect(try Self.names(folder) == [Self.part])
        }
    }

    @Test("Another run's partial file counts toward the limit")
    func strayPartialCounts() throws {
        try Self.withFolder { folder in
            try Self.write("000000000000000a.mp4", in: folder)
            try Self.write(Self.part, in: folder)
            FFmpegCache.trim(folder, maximumBytes: 150)
            #expect(try Self.names(folder) == [Self.part])
        }
    }
}
```

- [ ] **Step 3: Run** `swift test --filter FFmpegCacheTests`. Expected: build fails, no `expire` / `trim`.

- [ ] **Step 4: Implement** `maximumAge`, `expire`, `trim`, and `private static func isPartialFile(_:) -> Bool`. A partial name is exactly `<16 hex>.<UUID>.part.<mp4|mkv>` (the existing eviction test's `….X.part.mp4` does not match and stays untouched). `evict` adds partial sizes to its total but never deletes a partial.

- [ ] **Step 5: Run** `swift test --filter 'FFmpegCacheTests|TransportStreamSourceTests'`. Expected: PASS apart from baseline failures.

- [ ] **Step 6: Commit** `fix: expire ffmpeg cache files after 48 h and count partial files`

### Task 2: Reservations and trim on release

**Files:**
- Modify: `Sources/Processing/FFmpeg/FFmpegCache.swift`
- Test: `Tests/MosaicKitTests/FFmpegCacheTests.swift`

**Interfaces:**
- Consumes: `trim`, `expire`, `evict`.
- Produces:
  - `static func reserve(_ partial: URL, bytes: Int64, maximumBytes: Int64) -> Reservation`
  - `final class Reservation: Sendable { func end() }` (`end` is idempotent; `deinit` calls it)
  - `Lease.init(_ file: URL, trimmingTo maximumBytes: Int64? = nil)`
  - `static func hold(_ lease: Lease, for owner: AnyObject)` (the existing `hold(_:for:)` for a URL goes once Task 3 stops using it)

- [ ] **Step 1: Write the failing tests** (inside `FFmpegCacheTests`)

```swift
    static func threeFiles(in folder: URL) throws {
        for (age, name) in [(30, "0000000000000001.mp4"), (20, "0000000000000002.mp4"), (10, "0000000000000003.mp4")] {
            try write(name, in: folder, date: Date(timeIntervalSinceNow: -Double(age)))
        }
    }

    static func partial(_ name: String, in folder: URL) -> URL {
        FFmpegCache.partial(of: folder.appendingPathComponent(name))
    }

    @Test("Parallel jobs see each other's reservations")
    func reservations() throws {
        try Self.withFolder { folder in
            try Self.threeFiles(in: folder)
            let first = FFmpegCache.reserve(Self.partial("00000000000000f1.mp4", in: folder), bytes: 100, maximumBytes: 300)
            let second = FFmpegCache.reserve(Self.partial("00000000000000f2.mp4", in: folder), bytes: 100, maximumBytes: 300)
            #expect(try Self.names(folder) == ["0000000000000003.mp4"])
            first.end()
            second.end()
        }
    }

    @Test("A reserved partial is counted once, at the larger of its size and its reservation")
    func countedOnce() throws {
        try Self.withFolder { folder in
            try Self.threeFiles(in: folder)
            let partial = Self.partial("00000000000000f1.mp4", in: folder)
            let reservation = FFmpegCache.reserve(partial, bytes: 0, maximumBytes: 400)
            try Data(count: 200).write(to: partial)
            FFmpegCache.trim(folder, maximumBytes: 400)
            #expect(try Self.names(folder).filter { !$0.contains(".part.") }
                == ["0000000000000002.mp4", "0000000000000003.mp4"])
            reservation.end()
        }
    }

    @Test("A file larger than the limit still gets reserved")
    func oversized() throws {
        try Self.withFolder { folder in
            try Self.threeFiles(in: folder)
            let reservation = FFmpegCache.reserve(Self.partial("00000000000000f1.mp4", in: folder),
                                                  bytes: 1_000, maximumBytes: 300)
            #expect(try Self.names(folder).isEmpty)
            reservation.end()
        }
    }

    @Test("Releasing the last lease trims the folder")
    func trimOnRelease() throws {
        try Self.withFolder { folder in
            let file = try Self.write("000000000000000a.mp4", in: folder, bytes: 200)
            var first: FFmpegCache.Lease? = FFmpegCache.Lease(file, trimmingTo: 100)
            var second: FFmpegCache.Lease? = FFmpegCache.Lease(file, trimmingTo: 100)
            first = nil
            #expect(try Self.names(folder) == ["000000000000000a.mp4"])
            second = nil
            #expect(try Self.names(folder).isEmpty)
            _ = (first, second)
        }
    }

    @Test("A lease taken before the file exists protects it once written")
    func leaseBeforeWrite() throws {
        try Self.withFolder { folder in
            let lease = FFmpegCache.Lease(folder.appendingPathComponent("000000000000000a.mp4"))
            try Self.write("000000000000000a.mp4", in: folder)
            FFmpegCache.trim(folder, maximumBytes: 0)
            #expect(try Self.names(folder) == ["000000000000000a.mp4"])
            withExtendedLifetime(lease) {}
        }
    }
```

- [ ] **Step 2: Run** `swift test --filter FFmpegCacheTests`. Expected: build fails, no `reserve`.

- [ ] **Step 3: Implement.** Replace `held` with one `Mutex<State>` holding lease counts and reservations; eviction, reservation and deletion happen under that lock, so they are one step. Key both by the *folder's* resolved path plus the file name, so a key is the same before and after the file exists. `reserve` = expire, evict to fit `bytes`, record. A lease's `deinit` releases the lock first, then calls `trim` on the file's folder if it was the last lease and has a limit.

- [ ] **Step 4: Run** `swift test --filter 'FFmpegCacheTests|TransportStreamSourceTests'`. Expected: PASS apart from baseline.

- [ ] **Step 5: Commit** `fix: reserve ffmpeg cache space across parallel jobs`

### Task 3: Wire the writers, readers and `enable`

**Files:**
- Modify: `Sources/Processing/FFmpeg/SourceRouter.swift` (`prepare`, `copyStreams`)
- Modify: `Sources/Processing/FFmpeg/FFmpegExtracts.swift` (`make`, `encode`, `join`)
- Modify: `Sources/Processing/FFmpeg/FFmpegFallback.swift` (`enable`)
- Test: `Tests/MosaicKitTests/FFmpegCacheTests.swift`

**Interfaces:**
- Consumes: Task 2.
- Produces: `static func estimatedBytes(videoBitrate: Int, duration: Double) -> Int64` on `FFmpegExtracts` = `(videoBitrate + 192_000) * duration / 8`.

- [ ] **Step 1: Write the failing tests**

```swift
    #if os(macOS)
    @Test("An extract's size is estimated from its bitrates and duration")
    func extractEstimate() {
        #expect(FFmpegExtracts.estimatedBytes(videoBitrate: 7_808_000, duration: 2) == 2_000_000)
    }

    @Test("Enabling expires old files and leaves the size limit alone")
    func enableOnlyExpires() throws {
        try Self.withFolder { folder in
            try Self.write("000000000000000a.mp4", in: folder, date: Self.old)
            try Self.write("000000000000000b.mp4", in: folder)
            // Any executable passes validation; nothing is run.
            try FFmpegFallback.enable(ffmpegBinaryPath: "/bin/ls", ffprobeBinaryPath: "/bin/ls",
                                      cacheDirectory: folder, maximumCacheBytes: 1)
            defer { FFmpegFallback.disable() }
            #expect(try Self.names(folder) == ["000000000000000b.mp4"])
        }
    }
    #endif
```

`FFmpegFallback` is process-wide: put `enableOnlyExpires` wherever the other suites that enable it are serialized. If `/bin/ls` is refused by `FFmpegEncoder.validate`, use the suite's `ffmpegPath` and `.enabled(if:)` instead.

- [ ] **Step 2: Run** `swift test --filter FFmpegCacheTests`. Expected: build fails, no `estimatedBytes`.

- [ ] **Step 3: `enable`** calls `FFmpegCache.expire(directory)` after creating the folder.

- [ ] **Step 4: Writers.** `copyStreams`: replace the `evict` call with `reserve(partial, bytes: size ?? 0, …)`; after `publish`, `end()` then `trim`. `encode`: the same, with `estimatedBytes`; `make`/`encode` receive `source.settings.maximumCacheBytes`.

- [ ] **Step 5: Readers.** In `prepare`, create `Lease(file, trimmingTo: settings.maximumCacheBytes)` for the remux and seekable paths *before* `existing` / `remux` / `seekableInput`, and pass that same lease to the asset or `FFmpegSource`. In `FFmpegExtracts.make`, lease every extract file before encoding and attach those leases to the composition. Remove `hold(_ file: URL, for:)`.

- [ ] **Step 6: Run** `swift test --filter 'FFmpegCacheTests|TransportStreamSourceTests|FFmpegFallbackTests'`. Expected: PASS apart from baseline, with the ffmpeg-gated tests run, not skipped.

- [ ] **Step 7: Commit** `fix: hold the ffmpeg cache limit for copies and preview extracts`

### Task 4: Docs

**Files:**
- Modify: `Sources/Processing/FFmpeg/FFmpegFallback.swift` (doc comments of `enable`, `maximumCacheBytes`, `disable`)
- Modify: `README.md` ("Unreleased")
- Modify: `codebase-analysis-docs/CODEBASE_KNOWLEDGE.md`

- [ ] **Step 1:** Say in the doc comments and README: files unused for 48 hours are deleted while the process uses the fallback; the limit counts files being written; files in use are never deleted, so the folder can exceed the limit while they are.
- [ ] **Step 2:** Knowledge base: mark I-44 fixed, add I-49 for the parallel-job and stale-`.part` overshoot, and update the roadmap row that names I-44.
- [ ] **Step 3: Run** `swift test 2>&1 | tail -40`. Expected: only known failures.
- [ ] **Step 4: Commit** `docs: describe the ffmpeg cache limit and expiry`

---

## After the tasks (waits on the user and `mosaickit-4e`)

Once `fix/namingAndGradients` is on `main`: rebase, resolve README and knowledge-base overlaps, add this change to `MIGRATING-TO-2.0.3.md`, rerun `swift test`. Merge, push and tag `2.0.3` only with the user's OK.
