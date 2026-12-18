import Foundation
import Testing

@testable import MosaicKit

/// `ExistingOutputPolicy` (I-67): its persistence, the file-name parser behind the skip-by-pattern
/// resume and `OutputNaming.isGeneratedOutput` (I-70), the resolver that decides what happens to
/// a file that exists, and the publication modes of `OutputTransaction`.
struct ExistingOutputPolicyTests {
  private func scratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ExistingOutputPolicyTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func write(_ name: String, in directory: URL, bytes: Int = 4) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try Data(repeating: 0x41, count: bytes).write(to: url)
    return url
  }

  // MARK: Persistence

  @Test("Configs saved before 2.3.0 keep their meaning: overwrite true/false decode to a policy")
  func legacyOverwriteDecodes() throws {
    for (legacy, expected) in [(true, ExistingOutputPolicy.overwrite), (false, .skip)] {
      var mosaicJSON = try #require(
        JSONSerialization.jsonObject(
          with: JSONEncoder().encode(MosaicConfiguration())) as? [String: Any])
      mosaicJSON.removeValue(forKey: "existingOutputPolicy")
      mosaicJSON["overwrite"] = legacy
      let mosaic = try JSONDecoder().decode(
        MosaicConfiguration.self, from: JSONSerialization.data(withJSONObject: mosaicJSON))
      #expect(mosaic.existingOutputPolicy == expected)
      #expect(mosaic.overwrite == legacy)

      var previewJSON = try #require(
        JSONSerialization.jsonObject(
          with: JSONEncoder().encode(PreviewConfiguration())) as? [String: Any])
      previewJSON.removeValue(forKey: "existingOutputPolicy")
      previewJSON["overwrite"] = legacy
      let preview = try JSONDecoder().decode(
        PreviewConfiguration.self, from: JSONSerialization.data(withJSONObject: previewJSON))
      #expect(preview.existingOutputPolicy == expected)
      #expect(preview.overwrite == legacy)
    }
  }

  @Test("The policy key wins over overwrite, and every policy round-trips")
  func policyKeyWins() throws {
    for policy in ExistingOutputPolicy.allCases {
      var config = MosaicConfiguration()
      config.existingOutputPolicy = policy
      var json = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
      #expect(json["existingOutputPolicy"] as? String == policy.rawValue)
      #expect(json["overwrite"] as? Bool == (policy == .overwrite))
      json["overwrite"] = !(policy == .overwrite)  // an older writer's stale value
      let decoded = try JSONDecoder().decode(
        MosaicConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
      #expect(decoded.existingOutputPolicy == policy)

      var preview = PreviewConfiguration()
      preview.existingOutputPolicy = policy
      let again = try JSONDecoder().decode(
        PreviewConfiguration.self, from: JSONEncoder().encode(preview))
      #expect(again.existingOutputPolicy == policy)
    }
  }

  @Test("The overwrite flag is a view of the policy: true sets .overwrite, false only undoes it")
  func overwriteSetterSemantics() {
    var config = MosaicConfiguration()
    #expect(config.existingOutputPolicy == .skip)
    #expect(!config.overwrite)
    config.overwrite = true
    #expect(config.existingOutputPolicy == .overwrite)
    config.overwrite = false
    #expect(config.existingOutputPolicy == .skip)
    config.existingOutputPolicy = .uniqueSuffix
    config.overwrite = false
    #expect(config.existingOutputPolicy == .uniqueSuffix, "false must not downgrade a policy")

    var preview = PreviewConfiguration()
    preview.overwrite = true
    #expect(preview.existingOutputPolicy == .overwrite)
    preview.existingOutputPolicy = .fail
    preview.overwrite = false
    #expect(preview.existingOutputPolicy == .fail)
  }

  @Test("Thumbnail options decode without the new key and default to overwrite")
  func thumbnailOptionsDecodeIfPresent() throws {
    var json = try #require(
      JSONSerialization.jsonObject(
        with: JSONEncoder().encode(ThumbnailExtractionOptions(count: 3))) as? [String: Any])
    json.removeValue(forKey: "existingOutputPolicy")
    let decoded = try JSONDecoder().decode(
      ThumbnailExtractionOptions.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(decoded.existingOutputPolicy == .overwrite)
    let skipped = ThumbnailExtractionOptions(count: 3, existingOutputPolicy: .skip)
    #expect(
      try JSONDecoder().decode(
        ThumbnailExtractionOptions.self, from: JSONEncoder().encode(skipped)) == skipped)
  }

  // MARK: Name parser (I-70)

  @Test("isGeneratedOutput recognizes default mosaic, preview and animation names")
  func recognizesGeneratedNames() {
    let generated = [
      "film_mosaic_2026-12-16_01-10-36.heic",
      "film_mosaic_2026-12-16_01-10-36_2.jpg",
      "film_preview_2026-12-16_01-10-36.mp4",
      "small -film_mosaic_2026-12-16_01-10-36.webp",
      "my_mosaic_clip_mosaic_2026-12-16_01-10-36.PNG",
      "a b c_mosaic_2026-12-16_01-10-36.gif",
    ]
    for name in generated {
      #expect(OutputNaming.isGeneratedOutput(named: name), "\(name)")
      #expect(OutputNaming.isGeneratedOutput(URL(fileURLWithPath: "/lib/\(name)")))
    }
    let sources = [
      "film.mp4", "film_mosaic.heic", "film_mosaic_final.jpg", "film_mosaic_2026-12-16.jpg",
      "film_mosaic_2026-12-16_01-10-36.txt", "film_mosaic_2026-12-16_01-10-36_x.jpg",
      "film_mosaic_2026-12-16_01-10-36_.jpg", ".mosaickit-ABC.heic",
      "film_preview_2026-12-16_01-10-36",
      "film_mosaic_2026-12-16_01-10-36.scenes.json",
    ]
    for name in sources {
      #expect(!OutputNaming.isGeneratedOutput(named: name), "\(name)")
    }
  }

  @Test("DefaultName finds the stem, timestamp and counter, and compares outputs of one video")
  func defaultNameParts() throws {
    let first = try #require(OutputNaming.DefaultName("film_mosaic_2026-12-16_01-10-36.heic"))
    #expect(first.stem == "film" && first.marker == "_mosaic_")
    #expect(first.timestamp == "2026-12-16_01-10-36" && first.counter == nil)
    let counted = try #require(OutputNaming.DefaultName("film_mosaic_2027-01-01_00-00-00_3.HEIC"))
    #expect(counted.counter == 3 && first.isSameOutput(as: counted))
    let other = try #require(OutputNaming.DefaultName("film2_mosaic_2026-12-16_01-10-36.heic"))
    let preview = try #require(OutputNaming.DefaultName("film_preview_2026-12-16_01-10-36.heic"))
    let format = try #require(OutputNaming.DefaultName("film_mosaic_2026-12-16_01-10-36.png"))
    #expect(!first.isSameOutput(as: other))
    #expect(!first.isSameOutput(as: preview))
    #expect(!first.isSameOutput(as: format))
  }

  // MARK: Resolver

  @Test("skip: a default name matches an earlier run's file, and the newest one wins")
  func skipMatchesEarlierRuns() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    _ = try write("film_mosaic_2026-12-01_10-00-00.heic", in: directory)
    let newest = try write("film_mosaic_2026-12-10_10-00-00.heic", in: directory)
    _ = try write("film_mosaic_2026-12-10_10-00-00.jpg", in: directory)
    _ = try write("other_mosaic_2026-12-15_10-00-00.heic", in: directory)
    let planned = directory.appendingPathComponent("film_mosaic_2026-12-16_01-10-36.heic")

    let target = ExistingOutputResolver.resolve(
      planned: planned, policy: .skip, matchEarlierRuns: true)
    #expect(target.state == .willSkip)
    #expect(target.url.lastPathComponent == newest.lastPathComponent)
    #expect(target.existing?.lastPathComponent == newest.lastPathComponent)
  }

  @Test("skip: a counted file counts, a template name only matches itself")
  func skipCounterAndTemplateNames() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    _ = try write("film_mosaic_2026-12-02_10-00-00.heic", in: directory)
    let counted = try write("film_mosaic_2026-12-02_10-00-00_2.heic", in: directory)
    let planned = directory.appendingPathComponent("film_mosaic_2026-12-16_01-10-36.heic")
    #expect(
      ExistingOutputResolver.resolve(planned: planned, policy: .skip, matchEarlierRuns: true).url
        == counted)

    let templated = directory.appendingPathComponent("film_mosaic_2026-12-16_01-10-36.heic")
    #expect(
      ExistingOutputResolver.resolve(planned: templated, policy: .skip, matchEarlierRuns: false)
        .state == .willGenerate, "A template name is looked for as is")
    let exact = try write("Sheet - film.heic", in: directory)
    let target = ExistingOutputResolver.resolve(
      planned: exact, policy: .skip, matchEarlierRuns: false)
    #expect(target.state == .willSkip && target.url == exact)
  }

  @Test("Empty files and staging files are not outputs; the generator removes an empty one")
  func emptyAndStagingFilesAreIgnored() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    _ = try write(".mosaickit-\(UUID().uuidString).heic", in: directory)
    _ = try write("film_mosaic_2026-12-01_10-00-00.heic", in: directory, bytes: 0)
    let planned = directory.appendingPathComponent("film_mosaic_2026-12-16_01-10-36.heic")
    #expect(
      ExistingOutputResolver.resolve(planned: planned, policy: .skip, matchEarlierRuns: true).state
        == .willGenerate)

    let stale = try write("film_mosaic_2026-12-16_01-10-36.heic", in: directory, bytes: 0)
    // A fresh empty file may be a concurrent run's claim: it is kept.
    _ = ExistingOutputResolver.resolve(
      planned: stale, policy: .skip, matchEarlierRuns: true, removeStale: true)
    #expect(FileManager.default.fileExists(atPath: stale.path))
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: stale.path)
    let plan = ExistingOutputResolver.resolve(
      planned: stale, policy: .skip, matchEarlierRuns: true)
    #expect(plan.state == .willGenerate)
    #expect(FileManager.default.fileExists(atPath: stale.path), "A plan removes nothing")
    _ = ExistingOutputResolver.resolve(
      planned: stale, policy: .skip, matchEarlierRuns: true, removeStale: true)
    #expect(!FileManager.default.fileExists(atPath: stale.path))
  }

  @Test("overwrite replaces, fail stops, uniqueSuffix takes the first free counter")
  func otherPolicies() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let planned = try write("sheet.heic", in: directory)

    let overwrite = ExistingOutputResolver.resolve(
      planned: planned, policy: .overwrite, matchEarlierRuns: false)
    #expect(overwrite.state == .willOverwrite && overwrite.url == planned)

    let fail = ExistingOutputResolver.resolve(
      planned: planned, policy: .fail, matchEarlierRuns: false)
    #expect(fail.state == .willFail && fail.existing == planned)

    _ = try write("sheet_2.heic", in: directory)
    let unique = ExistingOutputResolver.resolve(
      planned: planned, policy: .uniqueSuffix, matchEarlierRuns: false)
    #expect(unique.state == .willRename)
    #expect(unique.url.lastPathComponent == "sheet_3.heic")

    let reserved = ExistingOutputResolver.resolve(
      planned: planned, policy: .uniqueSuffix, matchEarlierRuns: false,
      reserved: [ExistingOutputResolver.key(directory.appendingPathComponent("sheet_3.heic"))])
    #expect(reserved.url.lastPathComponent == "sheet_4.heic")

    let free = directory.appendingPathComponent("new.heic")
    for policy in ExistingOutputPolicy.allCases {
      let target = ExistingOutputResolver.resolve(
        planned: free, policy: policy, matchEarlierRuns: true)
      #expect(target.state == .willGenerate && target.url == free, "\(policy)")
    }
  }

  @Test("Paths compare without case or Unicode form")
  func keyIgnoresCaseAndNormalization() {
    let a = URL(fileURLWithPath: "/lib//Café/Film.HEIC")
    let b = URL(fileURLWithPath: "/lib/Cafe\u{301}/film.heic")
    #expect(ExistingOutputResolver.key(a) == ExistingOutputResolver.key(b))
  }

  // MARK: Publication modes

  @Test("uniqueSuffix publishes under the next free name and reports it")
  func uniqueSuffixPublication() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = try write("out.txt", in: directory)
    _ = try write("out_2.txt", in: directory)

    let transaction = try OutputTransaction(finalURL: finalURL, policy: .uniqueSuffix)
    defer { transaction.discard() }
    try Data("payload".utf8).write(to: transaction.stagingURL)
    let published = try transaction.commit()
    #expect(published.lastPathComponent == "out_3.txt")
    #expect(try Data(contentsOf: published) == Data("payload".utf8))
    #expect(try Data(contentsOf: finalURL) == Data(repeating: 0x41, count: 4), "Left untouched")
  }

  @Test("Two transactions racing for one name end up at different files")
  func uniqueSuffixRace() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.txt")
    let first = try OutputTransaction(finalURL: finalURL, policy: .uniqueSuffix)
    let second = try OutputTransaction(finalURL: finalURL, policy: .uniqueSuffix)
    defer {
      first.discard()
      second.discard()
    }
    try Data("1".utf8).write(to: first.stagingURL)
    try Data("2".utf8).write(to: second.stagingURL)
    let a = try first.commit()
    let b = try second.commit()
    #expect(a.lastPathComponent == "out.txt" && b.lastPathComponent == "out_2.txt")
  }

  @Test("skip and fail keep the lost-race error; overwrite replaces")
  func exclusiveAndReplacePublication() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = try write("out.txt", in: directory)

    for policy in [ExistingOutputPolicy.skip, .fail] {
      let transaction = try OutputTransaction(finalURL: finalURL, policy: policy)
      defer { transaction.discard() }
      try Data("new".utf8).write(to: transaction.stagingURL)
      #expect(throws: MosaicError.self) { try transaction.commit() }
      #expect(try Data(contentsOf: finalURL) == Data(repeating: 0x41, count: 4))
    }

    let replace = try OutputTransaction(finalURL: finalURL, policy: .overwrite)
    defer { replace.discard() }
    try Data("new".utf8).write(to: replace.stagingURL)
    #expect(try replace.commit() == finalURL)
    #expect(try Data(contentsOf: finalURL) == Data("new".utf8))
  }

  @Test("A commit with no staging file fails and leaves nothing at the final path")
  func failedCommitLeavesNothing() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let finalURL = directory.appendingPathComponent("out.txt")
    let transaction = try OutputTransaction(finalURL: finalURL, policy: .skip)
    defer { transaction.discard() }
    try Data("payload".utf8).write(to: transaction.stagingURL)
    try FileManager.default.removeItem(at: transaction.stagingURL)  // nothing to publish
    #expect(throws: (any Error).self) { try transaction.commit() }
    #expect(!FileManager.default.fileExists(atPath: finalURL.path))
  }

  @Test("A lost race on an already suffixed name goes to the next counter, not name_2_2")
  func lostRaceOnSuffixedName() throws {
    let directory = try scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    _ = try write("out.txt", in: directory)
    _ = try write("out_2.txt", in: directory)
    let transaction = try OutputTransaction(
      finalURL: directory.appendingPathComponent("out_2.txt"), policy: .uniqueSuffix)
    defer { transaction.discard() }
    try Data("payload".utf8).write(to: transaction.stagingURL)
    #expect(try transaction.commit().lastPathComponent == "out_3.txt")
    #expect(ExistingOutputResolver.splitSuffix(URL(fileURLWithPath: "/a/b_1.txt")).next == 2)
    #expect(ExistingOutputResolver.splitSuffix(URL(fileURLWithPath: "/a/b.txt")).next == 2)
  }
}
