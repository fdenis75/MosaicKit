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
    for output in entry.outputs where output.role != .sceneSidecar && output.role != .manifest {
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
  _ role: PlannedOutput.Role, requested: URL, target: ExistingOutputResolver.Target,
  metadata: [OutputMetadataKind] = []
) -> PlannedOutput {
  // A file that is left or refused gets nothing new.
  let applied = target.state == .willSkip || target.state == .willFail ? [] : metadata
  return PlannedOutput(
    role: role, url: target.url, state: target.state, requestedURL: requested,
    existingURL: target.existing, metadata: applied)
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
    existingURL: present ? url : nil, metadata: [])
}

/// A manifest follows its output like a sidecar: written with a generated, replaced or renamed
/// output, left alone with a skipped one.
private func manifest(for primary: PlannedOutput, inspectDisk: Bool = true) -> PlannedOutput {
  let url = OutputManifestStore.url(forOutput: primary.url)
  let present = inspectDisk && ExistingOutputResolver.fileState(at: url) == .present
  let state: PlannedOutputState
  switch primary.state {
  case .willSkip, .willFail: state = .willSkip
  default: state = present ? .willOverwrite : .willGenerate
  }
  return PlannedOutput(
    role: .manifest, url: url, state: state, requestedURL: url, existingURL: present ? url : nil,
    metadata: [])
}

/// The policy an animation that goes with a mosaic follows: with ``ExistingOutputPolicy/skipIfUnchanged``
/// it is left when the mosaic is, and made again when the mosaic is.
private func animationPolicy(
  _ policy: ExistingOutputPolicy, mosaic: PlannedOutputState
) -> ExistingOutputPolicy {
  guard policy == .skipIfUnchanged else { return policy }
  return mosaic == .willSkip ? .skip : .overwrite
}

private func merged(_ lists: [OutputWarning]...) -> [OutputWarning] {
  var result: [OutputWarning] = []
  for warning in lists.joined() where !result.contains(warning) { result.append(warning) }
  return result
}

/// What the folders of the outputs that will be written say about writing there (2.5.0, I-80):
/// not writable, or less free space than `minimumFreeSpace`. Outputs that are skipped need neither.
private func preflightWarnings(
  for outputs: [PlannedOutput], minimumFreeSpace: Int64?, allowCoordinated: Bool
) -> [OutputWarning] {
  var warnings: [OutputWarning] = []
  var seen = Set<String>()
  for output in outputs where output.state != .willSkip {
    let folder = output.url.deletingLastPathComponent()
    guard seen.insert(folder.standardizedFileURL.path).inserted else { continue }
    warnings += OutputPreflight.warnings(
      for: OutputPreflight.inspect(
        directory: folder, minimumFreeSpace: minimumFreeSpace, allowCoordinated: allowCoordinated))
  }
  return warnings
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
    let (resolved, grants) = resolvingOutputLocation()  // I-82
    defer { grants.stop() }
    return resolved.planOutputs(for: videos, runDate: runDate, inspectDisk: true)
  }

  /// The plan without looking at any file: the collisions between the videos' requested paths,
  /// which is all a batch coordinator needs before it starts.
  internal func planOutputs(for videos: [VideoInput], runDate: Date?, inspectDisk: Bool)
    -> OutputPlan
  {
    let date = runDate ?? self.runDate ?? Date()
    let batch = withBatch(videos)  // `{index}` is the rank in this list
    var builder = OutputPlanBuilder(kind: .mosaic, policy: existingOutputPolicy, runDate: date)
    for video in videos {
      builder.add(
        batch.plannedEntry(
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
    let root = effectiveOutputDirectory ?? video.url.deletingLastPathComponent()
    let directory = resolvedOutputDirectory(rootDirectory: root, video: video, referenceDate: date)
    let name = resolvedFilename(
      originalFilename: video.outputBaseName, videoInput: video, referenceDate: date)
    // Only a default name holds the run timestamp, so only it is looked for under other dates.
    let matchEarlierRuns = filenameTemplate == nil
    let policy = existingOutputPolicy
    var warnings = merged(directory.warnings, name.warnings)

    // `skipIfUnchanged` asks the manifest next to a file whether it was made from this source with
    // these settings.
    let identity = policy == .skipIfUnchanged && inspectDisk ? configId : nil
    let source = OutputManifest.Source(video: video)

    func resolve(
      _ url: URL, earlier: Bool, reserved: Set<String>, policy: ExistingOutputPolicy = policy,
      checkManifest: Bool = false
    ) -> ExistingOutputResolver.Target {
      ExistingOutputResolver.resolve(
        planned: url, policy: policy, matchEarlierRuns: earlier, removeStale: removeStale,
        reserved: reserved, inspectDisk: inspectDisk,
        unchanged: checkManifest && identity != nil
          ? {
            OutputManifestStore.isUnchanged(
              output: $0, kind: .mosaic, configId: identity ?? "", source: source)
          }
          : nil)
    }

    // What `fileMetadata` will apply to a file of this kind, and what it can't (2.5.0, I-81).
    func metadata(_ target: OutputFileMetadata.Target) -> [OutputMetadataKind] {
      let planned = fileMetadata.plan(for: target, video: video)
      warnings = merged(warnings, planned.warnings)
      return planned.kinds
    }

    var outputs: [PlannedOutput] = []
    let mosaicRequested = directory.url.appendingPathComponent(name.name)
    if gifMode == .gifOnly {
      let animation = resolvedAnimation(for: video, mosaicURL: mosaicRequested, date: date)
      warnings = merged(warnings, animation.warnings)
      let requested = animation.url
      let animationTarget = resolve(
        requested, earlier: matchEarlierRuns && animationFilenameTemplate == nil,
        reserved: reserved, checkManifest: true)
      let primary = output(
        .animation, requested: requested, target: animationTarget,
        metadata: metadata(.animation(animatedFormat)))
      outputs.append(primary)
      if writeManifest { outputs.append(manifest(for: primary, inspectDisk: inspectDisk)) }
    } else {
      let target = resolve(
        mosaicRequested, earlier: matchEarlierRuns, reserved: reserved, checkManifest: true)
      let primary = output(
        .mosaic, requested: mosaicRequested, target: target, metadata: metadata(.still(format)))
      outputs.append(primary)
      if gifMode == .withMosaic {
        // The animation follows the mosaic it goes with: an earlier run's, a suffixed one, or
        // the new one.
        let animation = resolvedAnimation(for: video, mosaicURL: target.url, date: date)
        warnings = merged(warnings, animation.warnings)
        let requested = animation.url
        var taken = reserved
        taken.insert(ExistingOutputResolver.key(target.url))
        outputs.append(
          output(
            .animation, requested: requested,
            target: resolve(
              requested, earlier: false, reserved: taken,
              policy: animationPolicy(policy, mosaic: target.state)),
            metadata: metadata(.animation(animatedFormat))))
      }
      if scenes.mode == .on, scenes.writeSidecar {
        outputs.append(sidecar(for: primary, inspectDisk: inspectDisk))
      }
      if writeManifest { outputs.append(manifest(for: primary, inspectDisk: inspectDisk)) }
    }
    if inspectDisk {
      warnings = merged(
        warnings,
        preflightWarnings(
          for: outputs, minimumFreeSpace: effectiveMinimumFreeSpace,
          allowCoordinated: coordinatedPublication))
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
    let (resolved, grants) = resolvingOutputLocations()  // I-82
    defer { grants.stop() }
    return resolved.planOutputs(for: videos, runDate: runDate, inspectDisk: true)
  }

  /// The plan without looking at any file; see the mosaic counterpart.
  internal func planOutputs(for videos: [VideoInput], runDate: Date?, inspectDisk: Bool)
    -> OutputPlan
  {
    let date = runDate ?? self.runDate ?? Date()
    let batch = withBatch(videos)  // `{index}` is the rank in this list
    var builder = OutputPlanBuilder(kind: .preview, policy: existingOutputPolicy, runDate: date)
    for video in videos {
      builder.add(
        batch.plannedEntry(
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
    let identity = existingOutputPolicy == .skipIfUnchanged && inspectDisk ? configId : nil
    let source = OutputManifest.Source(video: video)
    let target = ExistingOutputResolver.resolve(
      planned: requested, policy: existingOutputPolicy, matchEarlierRuns: filenameTemplate == nil,
      removeStale: removeStale, reserved: reserved, inspectDisk: inspectDisk,
      unchanged: identity.map { id in
        {
          OutputManifestStore.isUnchanged(
            output: $0, kind: .preview, configId: id, source: source)
        }
      })
    let planned = fileMetadata.plan(for: .preview, video: video)
    let primary = output(.preview, requested: requested, target: target, metadata: planned.kinds)
    var outputs = [primary]
    if scenes.mode == .on, scenes.writeSidecar {
      outputs.append(sidecar(for: primary, inspectDisk: inspectDisk))
    }
    if writeManifest { outputs.append(manifest(for: primary, inspectDisk: inspectDisk)) }
    var warnings = merged(directory.warnings, name.warnings, planned.warnings)
    if inspectDisk {
      warnings = merged(
        warnings,
        preflightWarnings(
          for: outputs, minimumFreeSpace: effectiveMinimumFreeSpace,
          allowCoordinated: coordinatedPublication))
    }
    return OutputPlanEntry(
      video: video, directory: directory.url, outputs: outputs, warnings: warnings)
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
