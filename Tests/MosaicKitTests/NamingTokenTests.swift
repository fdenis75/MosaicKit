import Foundation
import Testing

@testable import MosaicKit

/// The published token lists must match what the templates resolve, so apps that offer them
/// never show a token that stays literal, and never miss one that works.
struct NamingTokenTests {
  private let root = URL(fileURLWithPath: "/tmp/naming-token-tests")
  private let date = Date(timeIntervalSince1970: 1_700_000_000)
  private var context: OutputNamingContext {
    OutputNamingContext(
      video: VideoInput(canonicalID: UUID(), url: URL(fileURLWithPath: "/tmp/clip.mp4")),
      date: date, sourceRoot: nil)
  }

  @Test("Mosaic token lists match the resolved values")
  func mosaicListsMatchResolvers() {
    let config = MosaicConfiguration()
    #expect(
      Set(config.directoryTemplateValues(context: context, rootURL: root).keys)
        == Set(MosaicConfiguration.directoryTemplateTokens.map(\.name)))
    #expect(
      Set(config.filenameTemplateValues(context: context, name: "clip").keys)
        == Set(MosaicConfiguration.filenameTemplateTokens.map(\.name)))
  }

  @Test("Preview token lists match the resolved values")
  func previewListsMatchResolvers() {
    let config = PreviewConfiguration()
    #expect(
      Set(config.directoryTemplateValues(context: context, rootURL: root).keys)
        == Set(PreviewConfiguration.directoryTemplateTokens.map(\.name)))
    #expect(
      Set(config.filenameTemplateValues(context: context, name: "clip").keys)
        == Set(PreviewConfiguration.filenameTemplateTokens.map(\.name)))
  }

  @Test("Every published token is substituted end to end")
  func everyTokenResolves() async {
    let video = await VideoInput(
      url: URL(fileURLWithPath: "/tmp/naming-token-tests/source clip.mov"),
      title: "Naming Source",
      duration: 600,
      width: 1920,
      height: 1080,
      frameRate: 30,
      fileSize: 3_000_000,
      metadata: VideoMetadata(codec: "hevc", bitrate: 2_000_000, custom: [:])
    )
    func template(_ tokens: [NamingToken]) -> String {
      tokens.filter { $0.name != "root" }.map(\.placeholder).joined(separator: "_")
    }

    var mosaic = MosaicConfiguration()
    mosaic.outputDirectoryTemplate =
      "{root}/" + template(MosaicConfiguration.directoryTemplateTokens)
    mosaic.filenameTemplate = template(MosaicConfiguration.filenameTemplateTokens)
    let mosaicDirectory = mosaic.generateOutputDirectory(
      rootDirectory: root, videoInput: video, referenceDate: date)
    let mosaicName = mosaic.generateFilename(
      originalFilename: video.outputBaseName, videoInput: video, referenceDate: date)
    #expect(!mosaicDirectory.path.contains("{"))
    #expect(!mosaicName.contains("{"))

    var preview = PreviewConfiguration()
    preview.outputDirectory = root
    preview.outputDirectoryTemplate =
      "{root}/" + template(PreviewConfiguration.directoryTemplateTokens)
    preview.filenameTemplate = template(PreviewConfiguration.filenameTemplateTokens)
    #expect(!preview.generateOutputDirectory(for: video).path.contains("{"))
    #expect(!preview.generateFilename(for: video, referenceDate: date).contains("{"))
  }

  @Test("Token lists have unique names and braced placeholders")
  func listsAreWellFormed() {
    let lists = [
      MosaicConfiguration.directoryTemplateTokens, MosaicConfiguration.filenameTemplateTokens,
      PreviewConfiguration.directoryTemplateTokens, PreviewConfiguration.filenameTemplateTokens,
    ]
    for list in lists {
      #expect(Set(list.map(\.id)).count == list.count)
      for token in list {
        #expect(token.placeholder == "{\(token.name)}")
        #expect(!token.summary.isEmpty)
      }
    }
  }
}
