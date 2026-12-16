import Foundation

// MARK: - Plan assembly

/// Collects entries into an ``OutputPlan`` and finds the videos that claim one file.
internal struct OutputPlanBuilder {
  let kind: OutputPlan.Kind
  let policy: ExistingOutputPolicy
  let runDate: Date
  private(set) var entries: [OutputPlanEntry] = []
  /// Paths the entries so far end up at, for ``ExistingOutputPolicy/uniqueSuffix``.
  private(set) var reserved: Set<String> = []
  private var claims: [String: (url: URL, indexes: [Int])] = [:]
  private var claimOrder: [String] = []

  init(kind: OutputPlan.Kind, policy: ExistingOutputPolicy, runDate: Date) {
    self.kind = kind
    self.policy = policy
    self.runDate = runDate
  }

  mutating func add(_ entry: OutputPlanEntry) {
    let index = entries.count
    entries.append(entry)
    for output in entry.outputs where output.role != .sceneSidecar {
      // The requested path, before the policy: two videos that ask for one name collide even
      // when the first is "skipped" onto an earlier run's file.
      let key = ExistingOutputResolver.key(output.requestedURL)
      if claims[key] == nil {
        claims[key] = (output.requestedURL, [])
        claimOrder.append(key)
      }
      if claims[key]?.indexes.last != index { claims[key]?.indexes.append(index) }
      reserved.insert(ExistingOutputResolver.key(output.url))
    }
  }

  func build() -> OutputPlan {
    let collisions: [OutputCollision] =
      policy == .uniqueSuffix
      ? []
      : claimOrder.compactMap { key in
        guard let claim = claims[key], claim.indexes.count > 1 else { return nil }
        return OutputCollision(url: claim.url, entryIndexes: claim.indexes)
      }
    return OutputPlan(
      kind: kind, runDate: runDate, existingOutputPolicy: policy, entries: entries,
      collisions: collisions)
  }
}

private func output(
  _ role: PlannedOutput.Role, requested: URL, target: ExistingOutputResolver.Target
) -> PlannedOutput {
  PlannedOutput(
    role: role, url: target.url, state: target.state, requestedURL: requested,
    existingURL: target.existing)
}

/// A scene sidecar follows its output: it is written with a generated, replaced or renamed
/// output, and left alone with a skipped one.
private func sidecar(for primary: PlannedOutput, inspectDisk: Bool = true) -> PlannedOutput {
  let url = SceneSidecarStore.url(forOutput: primary.url)
  let present = inspectDisk && ExistingOutputResolver.fileState(at: url) == .present
  let state: PlannedOutputState
  switch primary.state {
  case .willSkip, .willFail: state = .willSkip
  default: state = present ? .willOverwrite : .willGenerate
  }
  return PlannedOutput(
    role: .sceneSidecar, url: url, state: state, requestedURL: url,
    existingURL: present ? url : nil)
}

private func merged(_ lists: [OutputWarning]...) -> [OutputWarning] {
  var result: [OutputWarning] = []
  for warning in lists.joined() where !result.contains(warning) { result.append(warning) }
  return result
}

// MARK: - Mosaic

extension MosaicConfiguration {
  /// ``plannedEntry(for:date:reserved:removeStale:inspectDisk:)`` for the generators: it lists
  /// the output folder, which can hold thousands of files on a network share, so it runs off the
  /// generator actor (rules card #6).
  @concurrent
  internal nonisolated func plannedEntryOffActor(
    for video: VideoInput, date: Date, removeStale: Bool
  ) async -> OutputPlanEntry {
    plannedEntry(for: video, date: date, removeStale: removeStale)
  }

  /// Where a run of these settings writes each video's files, and what it does with the ones
  /// that exist, without decoding or writing anything.
  ///
  /// The generators plan with this same code, so the URLs are the ones a generation then uses (a
  /// file that appears or goes away in between changes the answer). Use it to show a dry run,
  /// to preview a naming template with its warnings, or to find videos whose outputs collide.
  ///
  /// - Parameters:
  ///   - videos: The sources, in processing order. Only ``VideoInput/url`` and
  ///     ``VideoInput/title`` matter; no I/O is done on them.
  ///   - runDate: The batch date that `{date}`, `{time}` and the default names' timestamp read.
  ///     `nil` uses now. Pass one date to every call that belongs to one run.
  public func planOutputs(for videos: [VideoInput], runDate: Date? = nil) -> OutputPlan {
    planOutputs(for: videos, runDate: runDate, inspectDisk: true)
  }

  /// The plan without looking at any file: the collisions between the videos' requested paths,
  /// which is all a batch coordinator needs before it starts.
  internal func planOutputs(for videos: [VideoInput], runDate: Date?, inspectDisk: Bool)
    -> OutputPlan
  {
    let date = runDate ?? self.runDate ?? Date()
    var builder = OutputPlanBuilder(kind: .mosaic, policy: existingOutputPolicy, runDate: date)
    for video in videos {
      builder.add(
        plannedEntry(
          for: video, date: date, reserved: builder.reserved, inspectDisk: inspectDisk))
    }
    return builder.build()
  }

  /// One video's planned outputs. The generator calls it with `removeStale` so an empty file
  /// left at the final path doesn't stop the exclusive publication.
  internal func plannedEntry(
    for video: VideoInput, date: Date, reserved: Set<String> = [], removeStale: Bool = false,
    inspectDisk: Bool = true
  ) -> OutputPlanEntry {
    let root = outputdirectory ?? video.url.deletingLastPathComponent()
    let directory = resolvedOutputDirectory(rootDirectory: root, referenceDate: date)
    let name = resolvedFilename(
      originalFilename: video.outputBaseName, videoInput: video, referenceDate: date)
    // Only a default name holds the run timestamp, so only it is looked for under other dates.
    let matchEarlierRuns = filenameTemplate == nil
    let policy = existingOutputPolicy
    var warnings = merged(directory.warnings, name.warnings)

    func resolve(_ url: URL, earlier: Bool, reserved: Set<String>) -> ExistingOutputResolver.Target {
      ExistingOutputResolver.resolve(
        planned: url, policy: policy, matchEarlierRuns: earlier, removeStale: removeStale,
        reserved: reserved, inspectDisk: inspectDisk)
    }

    var outputs: [PlannedOutput] = []
    let mosaicRequested = directory.url.appendingPathComponent(name.name)
    if gifMode == .gifOnly {
      let animationName = animationFilename(forMosaicFilename: name.name)
      warnings = merged(warnings, OutputPathResolver.segmentWarnings(in: [animationName]))
      let requested = directory.url.appendingPathComponent(animationName)
      outputs.append(
        output(
          .animation, requested: requested,
          target: resolve(requested, earlier: matchEarlierRuns, reserved: reserved)))
    } else {
      let target = resolve(mosaicRequested, earlier: matchEarlierRuns, reserved: reserved)
      let primary = output(.mosaic, requested: mosaicRequested, target: target)
      outputs.append(primary)
      if gifMode == .withMosaic {
        // The animation follows the mosaic it goes with: an earlier run's, a suffixed one, or
        // the new one.
        let animationName = animationFilename(forMosaicFilename: target.url.lastPathComponent)
        warnings = merged(warnings, OutputPathResolver.segmentWarnings(in: [animationName]))
        let requested = target.url.deletingLastPathComponent().appendingPathComponent(
          animationName)
        var taken = reserved
        taken.insert(ExistingOutputResolver.key(target.url))
        outputs.append(
          output(
            .animation, requested: requested,
            target: resolve(requested, earlier: false, reserved: taken)))
      }
      if scenes.mode == .on, scenes.writeSidecar {
        outputs.append(sidecar(for: primary, inspectDisk: inspectDisk))
      }
    }
    return OutputPlanEntry(
      video: video, directory: directory.url, outputs: outputs, warnings: warnings)
  }
}

// MARK: - Preview

extension PreviewConfiguration {
  /// The generator's planning, off the actor; see the mosaic counterpart.
  @concurrent
  internal nonisolated func plannedEntryOffActor(
    for video: VideoInput, date: Date, removeStale: Bool
  ) async -> OutputPlanEntry {
    plannedEntry(for: video, date: date, removeStale: removeStale)
  }

  /// Where a run of these settings writes each video's preview, and what it does with the ones
  /// that exist, without decoding or writing anything. See
  /// ``MosaicConfiguration/planOutputs(for:runDate:)``.
  public func planOutputs(for videos: [VideoInput], runDate: Date? = nil) -> OutputPlan {
    planOutputs(for: videos, runDate: runDate, inspectDisk: true)
  }

  /// The plan without looking at any file; see the mosaic counterpart.
  internal func planOutputs(for videos: [VideoInput], runDate: Date?, inspectDisk: Bool)
    -> OutputPlan
  {
    let date = runDate ?? self.runDate ?? Date()
    var builder = OutputPlanBuilder(kind: .preview, policy: existingOutputPolicy, runDate: date)
    for video in videos {
      builder.add(
        plannedEntry(
          for: video, date: date, reserved: builder.reserved, inspectDisk: inspectDisk))
    }
    return builder.build()
  }

  /// One video's planned preview.
  internal func plannedEntry(
    for video: VideoInput, date: Date, reserved: Set<String> = [], removeStale: Bool = false,
    inspectDisk: Bool = true
  ) -> OutputPlanEntry {
    let directory = resolvedOutputDirectory(for: video, referenceDate: date)
    let name = resolvedFilename(for: video, referenceDate: date)
    let requested = directory.url.appendingPathComponent(name.name)
    let target = ExistingOutputResolver.resolve(
      planned: requested, policy: existingOutputPolicy, matchEarlierRuns: filenameTemplate == nil,
      removeStale: removeStale, reserved: reserved, inspectDisk: inspectDisk)
    let primary = output(.preview, requested: requested, target: target)
    var outputs = [primary]
    if scenes.mode == .on, scenes.writeSidecar {
      outputs.append(sidecar(for: primary, inspectDisk: inspectDisk))
    }
    return OutputPlanEntry(
      video: video, directory: directory.url, outputs: outputs,
      warnings: merged(directory.warnings, name.warnings))
  }
}

extension OutputPlan {
  /// For each video that comes second or later in a collision, the error it fails with, keyed by
  /// ``VideoInput/id``. A repeat of the first video itself (the same input twice) is left alone.
  internal func blockedVideos() -> [UUID: MosaicError] {
    var blocked: [UUID: MosaicError] = [:]
    for collision in collisions {
      let first = entries[collision.entryIndexes[0]].video
      for index in collision.entryIndexes.dropFirst() {
        let video = entries[index].video
        guard video.id != first.id else { continue }
        blocked[video.id] = MosaicError.outputCollision(collision.url, firstSource: first.url)
      }
    }
    return blocked
  }

  /// The same, keyed by source URL, for batches that are given file URLs.
  internal func blockedSources() -> [URL: MosaicError] {
    var blocked: [URL: MosaicError] = [:]
    for collision in collisions {
      let first = entries[collision.entryIndexes[0]].video
      for index in collision.entryIndexes.dropFirst() {
        let video = entries[index].video
        guard video.url != first.url else { continue }
        blocked[video.url] = MosaicError.outputCollision(collision.url, firstSource: first.url)
      }
    }
    return blocked
  }
}
