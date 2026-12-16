import Foundation

// Output folder and file names of a mosaic and its animation. The rules that are common to
// every output (the `{root}` base, absolute templates, the extension, the 255-byte limit) live in
// `OutputPathResolver`; this file holds what is specific to a mosaic: its tokens, its folder rule,
// its default names.

extension MosaicConfiguration {
  // MARK: - Context

  /// What the templates can read about `video` in this run.
  internal func namingContext(for video: VideoInput, date: Date) -> OutputNamingContext {
    OutputNamingContext(
      video: video, date: date, sourceRoot: sourceRoot,
      rank: batchRanks?.rank(of: video.url) ?? 1, batchSize: batchRanks?.size ?? 1)
  }

  /// The frame count the density rule asks for, for `{frames}`: what the mosaic samples, not
  /// the number of cells the finished layout holds (a `.custom` or `.auto` layout can place
  /// a few more or fewer). `nil` when the video's duration or size is unknown.
  internal func requestedFrameCount(for video: VideoInput) -> Int? {
    guard let duration = video.duration, duration.isFinite, duration > 0,
      let aspect = video.aspectRatio, aspect.isFinite
    else { return nil }
    let layoutType = MetalMosaicGenerator.effectiveLayoutType(config: self, forIphone: false)
    let processor = LayoutProcessor()
    processor.mosaicAspectRatio = layout.aspectRatio.ratio
    var count = processor.calculateThumbnailCount(
      duration: duration, width: width, density: density, layoutType: layoutType,
      videoAR: aspect, grid: layoutType == .fixedGrid ? layout.grid : nil)
    if layoutType == .classic,
      let budget = MetalMosaicGenerator.autoCellBudget(
        duration: duration, frameRate: video.frameRate, accurate: useAccurateTimestamps)
    {
      count = min(count, max(budget, 1))
    }
    return count > 0 ? count : nil
  }

  /// `40` for a compression quality of 0.4.
  internal var qualityToken: String {
    String(Int((compressionQuality.isFinite ? compressionQuality : 0) * 100).clamped(0, 100))
  }

  // MARK: - Animation

  /// Returns the URL where the animated image would be saved for a given video.
  ///
  /// By default it is in the mosaic's folder, named after the mosaic's file:
  /// `<name>_<gifSize>_<fps>fps_<timestamp>.<ext>` (2.4.0; before, `small -<mosaic name>.<ext>`),
  /// with the extension of `animatedFormat` (`.gif`, `.heics`, or `.webp`).
  /// ``animationFilenameTemplate`` and ``animationOutputDirectoryTemplate`` change both.
  ///
  /// - Parameters:
  ///   - referenceDate: The date/time used to resolve `{date}`/`{time}`
  ///   tokens and the default name's timestamp. Defaults to the batch's run date, else
  ///   `Date()`; callers that also call `generateOutputDirectory(...)` for the same logical save
  ///   operation (e.g. an existence check followed by the actual save) should
  ///   pass the same `referenceDate` to both so a `{time}` token can't resolve
  ///   to two different directories.
  ///   - video: Source video used to resolve the output path.
  public func animatedOutputURL(for video: VideoInput, referenceDate: Date? = nil) -> URL {
    let referenceDate = referenceDate ?? runDate ?? Date()
    let rootFolder = effectiveOutputDirectory ?? video.url.deletingLastPathComponent()
    let outputDir = resolvedOutputDirectory(
      rootDirectory: rootFolder, video: video, referenceDate: referenceDate
    ).url
    let mosaicName = resolvedFilename(
      originalFilename: video.outputBaseName, videoInput: video, referenceDate: referenceDate
    ).name
    return resolvedAnimation(
      for: video, mosaicURL: outputDir.appendingPathComponent(mosaicName), date: referenceDate
    ).url
  }

  /// The animation's default file name for a mosaic file name:
  /// `<name>_<gifSize>_<fps>fps_<timestamp>[_N].<ext>` when the mosaic has a default name (the
  /// name and timestamp are the mosaic's, so a mosaic that is reused or renamed gives its
  /// animation the same base), else `<mosaic name>_<gifSize>_<fps>fps.<ext>`.
  internal func animationFilename(forMosaicFilename mosaicFilename: String) -> String {
    let suffix = "\(gifSize.name)_\(Self.tokenNumber(gifFps))fps"
    let name: String
    if let parsed = OutputNaming.DefaultName(mosaicFilename), parsed.marker == "_mosaic_" {
      name =
        "\(parsed.stem)_\(suffix)_\(parsed.timestamp)" + (parsed.counter.map { "_\($0)" } ?? "")
    } else {
      name = "\((mosaicFilename as NSString).deletingPathExtension)_\(suffix)"
    }
    return name + ".\(animatedFormat.fileExtension)"
  }

  /// Where the animation of `video` goes, given the mosaic file it goes with, and what the
  /// resolution noticed.
  ///
  /// The default is the mosaic's folder and ``animationFilename(forMosaicFilename:)``. A template
  /// sets the folder, the name, or both, and then no longer follows the mosaic's name.
  internal func resolvedAnimation(
    for video: VideoInput, mosaicURL: URL, date: Date
  ) -> (url: URL, warnings: [OutputWarning]) {
    let context = namingContext(for: video, date: date)
    var warnings: [OutputWarning] = []
    var folder = mosaicURL.deletingLastPathComponent()
    if let template = animationOutputDirectoryTemplate {
      let root = effectiveOutputDirectory ?? video.url.deletingLastPathComponent()
      let resolved = OutputPathResolver.directory(
        template: template, root: root,
        values: animationDirectoryTemplateValues(context: context, rootURL: root), date: date)
      folder = resolved.url
      warnings += resolved.warnings
      let (mirrored, mirrorWarnings) = mirroredFolder(
        folder, context: context, templates: [template])
      folder = mirrored
      warnings += mirrorWarnings
    }
    let name: String
    if let template = animationFilenameTemplate {
      let resolved = OutputPathResolver.filename(
        template: template,
        values: animationFilenameTemplateValues(
          context: context, name: sanitizedName(for: video, fullPath: fullPathInName)),
        fileExtension: animatedFormat.fileExtension, date: date)
      name = resolved.name
      warnings += resolved.warnings
    } else {
      name = animationFilename(forMosaicFilename: mosaicURL.lastPathComponent)
    }
    warnings += OutputPathResolver.segmentWarnings(in: [name])
    return (folder.appendingPathComponent(name), warnings)
  }

  /// Returns the URL where the animated GIF would be saved for a given video.
  @available(*, deprecated, renamed: "animatedOutputURL(for:)")
  public func gifOutputURL(for video: VideoInput) -> URL {
    animatedOutputURL(for: video)
  }

  // MARK: - Folder

  /// Generate the structured output path.
  /// Format: `{rootDir}/{configHash}/`, or the template's folder (see ``outputFolderLayout``),
  /// with the source's tree below it under ``mirrorSourceTree``.
  /// - Parameters:
  ///   - rootDirectory: The root directory for output
  ///   - videoInput: The video input (used for template token resolution)
  ///   - referenceDate: The date/time used to resolve `{date}`/`{time}` tokens
  ///     in `outputDirectoryTemplate`. `nil` uses the batch's run date, else `Date()`; callers that
  ///     resolve the output directory more than once for the same logical
  ///     save operation (e.g. an existence check followed by the actual
  ///     save) should pass the same `referenceDate` to every call so a
  ///     `{time}` token can't resolve to two different directories.
  /// - Returns: The full output directory URL
  public func generateOutputDirectory(
    rootDirectory: URL, videoInput: VideoInput, referenceDate: Date? = nil
  ) -> URL {
    resolvedOutputDirectory(
      rootDirectory: rootDirectory, video: videoInput, referenceDate: referenceDate
    ).url
  }

  /// What the folder rule is for this configuration, and why a template is left unused.
  private var folderRule: (mode: OutputFolderLayout, unused: String?) {
    switch outputFolderLayout {
    case .automatic:
      if !createOutputSubdirectory {
        return (
          .baseFolder,
          outputDirectoryTemplate == nil ? nil : "createOutputSubdirectory is false"
        )
      }
      return (outputDirectoryTemplate == nil ? .configurationSubfolder : .template, nil)
    case .baseFolder:
      return (
        .baseFolder, outputDirectoryTemplate == nil ? nil : "outputFolderLayout is baseFolder"
      )
    case .configurationSubfolder:
      return (
        .configurationSubfolder,
        outputDirectoryTemplate == nil ? nil : "outputFolderLayout is configurationSubfolder"
      )
    case .template:
      // Without a template the request can't be met; `validate()` rejects it, and the historical
      // subfolder keeps a direct call from writing into the root.
      return (outputDirectoryTemplate == nil ? .configurationSubfolder : .template, nil)
    }
  }

  /// ``generateOutputDirectory(rootDirectory:videoInput:referenceDate:)`` and what it noticed.
  internal func resolvedOutputDirectory(
    rootDirectory: URL, video: VideoInput, referenceDate: Date?
  ) -> (url: URL, warnings: [OutputWarning]) {
    let date = referenceDate ?? runDate ?? Date()
    let context = namingContext(for: video, date: date)
    let rule = folderRule
    var warnings: [OutputWarning] = []
    if let reason = rule.unused { warnings.append(.directoryTemplateIgnored(reason: reason)) }

    var folder: URL
    var usedTemplate: String?
    switch rule.mode {
    case .template:
      let template = outputDirectoryTemplate ?? ""
      let resolved = OutputPathResolver.directory(
        template: template, root: rootDirectory,
        values: directoryTemplateValues(context: context, rootURL: rootDirectory), date: date)
      folder = resolved.url
      warnings += resolved.warnings
      usedTemplate = template
    case .configurationSubfolder:
      folder = rootDirectory.appendingPathComponent(configurationHash)
    case .baseFolder, .automatic:
      folder = rootDirectory
    }
    let (mirrored, mirrorWarnings) = mirroredFolder(
      folder, context: context, templates: usedTemplate.map { [$0] } ?? [])
    return (mirrored, warnings + mirrorWarnings)
  }

  /// `folder` with the source's folder tree below it, when ``mirrorSourceTree`` is on and no
  /// template of `templates` already places `{relativeDir}`.
  private func mirroredFolder(
    _ folder: URL, context: OutputNamingContext, templates: [String]
  ) -> (URL, [OutputWarning]) {
    guard mirrorSourceTree, !templates.contains(where: { $0.contains("{relativeDir}") }) else {
      return (folder, [])
    }
    guard let components = context.relativeComponents(nameSanitization) else {
      return (folder, [.sourceRootUnavailable])
    }
    return (components.filter { !$0.isEmpty }.reduce(folder) { $0.appendingPathComponent($1) }, [])
  }

  // MARK: - File name

  /// Generate the output filename.
  /// Format: {originalFilename}_mosaic_{yyyy-MM-dd_HH-mm-ss}.{extension}
  /// Or with fullPathInName: _volumes_ext-3_dir1_dir2_{originalFilename}_mosaic_{timestamp}.{extension}
  /// The timestamp is `referenceDate`; every file of one batch gets the same one.
  /// - Parameters:
  ///   - originalFilename: The original video filename
  ///   - videoInput: The video input; its URL gives the path when `fullPathInName` is set
  ///   - referenceDate: Timestamp for the default name, and `{date}` of a template; `nil` uses
  ///     the batch's run date, else now
  /// - Returns: The sanitized filename (default: `<name>_mosaic_<timestamp>.<ext>`)
  public func generateFilename(
    originalFilename: String, videoInput: VideoInput, referenceDate: Date? = nil
  ) -> String {
    resolvedFilename(
      originalFilename: originalFilename, videoInput: videoInput, referenceDate: referenceDate
    ).name
  }

  /// ``generateFilename(originalFilename:videoInput:referenceDate:)`` and what it noticed.
  internal func resolvedFilename(
    originalFilename: String, videoInput: VideoInput, referenceDate: Date?
  ) -> (name: String, warnings: [OutputWarning]) {
    let referenceDate = referenceDate ?? runDate ?? Date()
    let sanitizedName = nameSanitization.apply(to: originalFilename)

    if let template = filenameTemplate {
      var name = sanitizedName
      if fullPathInName {
        // Include full path: _volumes_ext-3_dir1_dir2_movie. Keep room for the rest of the
        // template within the 255-byte file name limit: the front of the path goes first, so
        // the video's own name stays.
        name = OutputPathResolver.trimmedFromFront(
          "_\(sanitizedFolderPath(of: videoInput))_\(sanitizedName)", toBytes: 200)
      }
      return OutputPathResolver.filename(
        template: template,
        values: filenameTemplateValues(
          context: namingContext(for: videoInput, date: referenceDate), name: name),
        fileExtension: format.fileExtension, date: referenceDate)
    }

    // Build base filename
    var filename: String
    if fullPathInName {
      // Include full path: _volumes_ext-3_dir1_dir2_movie
      filename = "_\(sanitizedFolderPath(of: videoInput))_\(sanitizedName)"
    } else {
      filename = sanitizedName
    }

    // Truncate if too long (reserve space for suffix)
    let maxBaseLength = 200
    if filename.count > maxBaseLength {
      filename = String(filename.prefix(maxBaseLength))
    }

    // Default name: the run's timestamp, not the hash (the folder already carries the hash).
    let name =
      "\(filename)_mosaic_\(OutputPathResolver.timestampString(referenceDate)).\(format.fileExtension)"
    return (name, OutputPathResolver.segmentWarnings(in: [name]))
  }

  /// The video's folder path with every component sanitized and joined by `_`.
  private func sanitizedFolderPath(of video: VideoInput) -> String {
    video.url.deletingLastPathComponent().path
      .components(separatedBy: "/").filter { !$0.isEmpty }
      .map { nameSanitization.apply(to: $0) }.joined(separator: "_")
  }

  /// `{name}`: the sanitized name, with the folder path in front under `fullPath`.
  private func sanitizedName(for video: VideoInput, fullPath: Bool) -> String {
    let name = nameSanitization.apply(to: video.outputBaseName)
    guard fullPath else { return name }
    return OutputPathResolver.trimmedFromFront(
      "_\(sanitizedFolderPath(of: video))_\(name)", toBytes: 200)
  }

  // MARK: - Token values

  /// The value of each ``directoryTemplateTokens`` entry, keyed by token name.
  internal func directoryTemplateValues(
    context: OutputNamingContext, rootURL: URL
  ) -> [String: String?] {
    var values = context.sharedValues(sanitization: nameSanitization, joiner: "/")
    values.merge(
      [
        "root": rootURL.path,
        "name": nameSanitization.apply(to: context.video.outputBaseName),
        "hash": configurationHash,
        "width": String(width),
        "density": density.name,
        "aspectRatio": layout.aspectRatio.rawValue.replacingOccurrences(of: ":", with: "-"),
        "layout": layoutToken,
        "scenes": scenes.mode == .on ? "scenes" : "noscenes",
        "frames": requestedFrameCount(for: context.video).map(String.init),
        "quality": qualityToken,
        "configId": configId,
        "date": OutputPathResolver.dateString(context.date),
        "time": OutputPathResolver.timeString(context.date),
      ]
    ) { $1 }
    return values
  }

  /// The value of each ``filenameTemplateTokens`` entry, keyed by token name. `name` is the
  /// sanitized video name (with its path under ``fullPathInName``).
  internal func filenameTemplateValues(
    context: OutputNamingContext, name: String
  ) -> [String: String?] {
    var values = context.sharedValues(sanitization: nameSanitization, joiner: "_")
    values.merge(
      [
        "name": name,
        "ext": format.fileExtension,
        "width": String(width),
        "density": density.name,
        "aspectRatio": layout.aspectRatio.rawValue.replacingOccurrences(of: ":", with: "-"),
        "layout": layoutToken,
        "hash": configurationHash,
        "scenes": scenes.mode == .on ? "scenes" : "noscenes",
        "frames": requestedFrameCount(for: context.video).map(String.init),
        "quality": qualityToken,
        "configId": configId,
        "date": OutputPathResolver.dateString(context.date),
        "time": OutputPathResolver.timeString(context.date),
      ]
    ) { $1 }
    return values
  }

  /// ``directoryTemplateValues(context:rootURL:)`` plus the animation's own tokens.
  internal func animationDirectoryTemplateValues(
    context: OutputNamingContext, rootURL: URL
  ) -> [String: String?] {
    var values = directoryTemplateValues(context: context, rootURL: rootURL)
    values.merge(animationValues) { $1 }
    return values
  }

  /// ``filenameTemplateValues(context:name:)`` plus the animation's own tokens; `ext` is the animation's.
  internal func animationFilenameTemplateValues(
    context: OutputNamingContext, name: String
  ) -> [String: String?] {
    var values = filenameTemplateValues(context: context, name: name)
    values.merge(animationValues) { $1 }
    return values
  }

  private var animationValues: [String: String?] {
    [
      "fps": Self.tokenNumber(gifFps),
      "gifSize": gifSize.name,
      "animatedFormat": animatedFormat.rawValue,
      "ext": animatedFormat.fileExtension,
    ]
  }
}

extension Int {
  fileprivate func clamped(_ lower: Int, _ upper: Int) -> Int {
    Swift.min(Swift.max(self, lower), upper)
  }
}
