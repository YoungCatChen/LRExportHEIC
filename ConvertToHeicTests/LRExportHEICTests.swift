import CoreImage
import Foundation
import ImageIO
import XCTest

#if SWIFT_PACKAGE
  @testable import ConvertToHeic
  @testable import HEIFEncoding
#endif

final class LRExportHEICTests: XCTestCase {
  private var temporaryDirectory: URL!
  private let context = CIContext()
  private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

  override func setUpWithError() throws {
    temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: temporaryDirectory,
      withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let temporaryDirectory {
      try? FileManager.default.removeItem(at: temporaryDirectory)
    }
  }

  func testParsesSDRAndHDRInputs() throws {
    let sdrCmd = try parseCLI([
      "--quality", "0.75",
      "--output-bit-depth", "8",
      "--sdr-from", "primary.tif",
      "output.heic",
    ])
    XCTAssertEqual(sdrCmd.sdrFrom, "primary.tif")
    XCTAssertNil(sdrCmd.hdrFrom)
    XCTAssertEqual(sdrCmd.outputPath, "output.heic")
  }

  func testRejectsRemovedOrInvalidFlags() throws {
    XCTAssertThrowsError(
      try parseCLI([
        "--quality", "0.75",
        "--output-color-space", "DisplayP3",
        "--sdr-from", "sdr.tif",
        "output.heic",
      ]))
    XCTAssertThrowsError(
      try parseCLI([
        "--quality", "0.75",
        "output.heic",
      ]))
  }

  func testDumpOptionsSerializesCLIOptionContractOnly() throws {
    let dumpURL = temporaryDirectory.appendingPathComponent("dumped.json")
    let outputURL = temporaryDirectory.appendingPathComponent("skipped.heic")

    var cmd = try parseCLI([
      "--verbose",
      "--size-limit", "250000",
      "--size-limit-accuracy", "0.85",
      "--min-quality", "0.15",
      "--max-quality", "0.92",
      "--output-bit-depth", "10",
      "--sdr-from", "/nonexistent/input-need-not-be-read.tif",
      "--dump-options", dumpURL.path,
      outputURL.path,
    ])
    try cmd.run()

    XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path))
    let json = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: dumpURL))
        as? [String: Any])
    XCTAssertEqual(
      json["sdrFrom"] as? String,
      "/nonexistent/input-need-not-be-read.tif")
    XCTAssertEqual(json["outputPath"] as? String, outputURL.path)
    XCTAssertEqual(json["outputBitDepth"] as? Int, 10)
    XCTAssertNil(json["outputColorSpace"])
  }

  func testWritesPhysicalBitDepthsAndColorSpacesAcrossAllGamuts() throws {
    let sdrCases: [(CFString, HEIFBitDepth, String)] = [
      (CGColorSpace.sRGB, .eight, "sRGB"),
      (CGColorSpace.displayP3, .ten, "Display P3"),
      (CGColorSpace.adobeRGB1998, .ten, "Adobe RGB"),
      (CGColorSpace.itur_2020, .ten, "2020"),
      (CGColorSpace.linearSRGB, .ten, "sRGB"),
    ]
    for (idx, (spaceName, depth, expectedProfileSubstring))
      in sdrCases
      .enumerated()
    {
      let outURL = temporaryDirectory.appendingPathComponent(
        "sdr-\(idx).heic")
      let img = makePatternImage(
        width: 64,
        height: 48,
        colorSpaceName: spaceName,
        peakScale: 1.0)
      try writeHEIF(
        HEIFEncodingRequest(representation: .sdr(img), outputBitDepth: depth),
        to: outURL,
        quality: 0.85,
        verbose: false)
      XCTAssertEqual(try primaryDepth(of: outURL), depth.rawValue)
      XCTAssertNil(try gainMapDescription(of: outURL))
      let profile = try XCTUnwrap(
        try primaryProperties(of: outURL)[kCGImagePropertyProfileName]
          as? String)
      XCTAssertTrue(
        profile.localizedCaseInsensitiveContains(expectedProfileSubstring),
        "Expected '\(expectedProfileSubstring)' in '\(profile)'")
    }

    let hdrCases: [(CFString, String)] = [
      (CGColorSpace.extendedLinearSRGB, "709"),
      (CGColorSpace.extendedLinearDisplayP3, "P3"),
      (CGColorSpace.extendedLinearITUR_2020, "2100"),
    ]
    for (idx, (spaceName, expectedGamutSubstring)) in hdrCases.enumerated() {
      let outURL = temporaryDirectory.appendingPathComponent(
        "hdr-\(idx).heic")
      let hdr = makePatternImage(
        width: 64,
        height: 48,
        colorSpaceName: spaceName,
        peakScale: 4.0)
      try writeHEIF(
        HEIFEncodingRequest(representation: .hdr(hdr), outputBitDepth: .ten),
        to: outURL,
        quality: 0.85,
        verbose: false)
      XCTAssertEqual(try primaryDepth(of: outURL), 10)
      XCTAssertNil(try gainMapDescription(of: outURL))
      let profile = try XCTUnwrap(
        try primaryProperties(of: outURL)[kCGImagePropertyProfileName]
          as? String)
      XCTAssertTrue(profile.localizedCaseInsensitiveContains("PQ"))
      XCTAssertTrue(
        profile.localizedCaseInsensitiveContains(expectedGamutSubstring),
        "Expected '\(expectedGamutSubstring)' in '\(profile)'")
    }
  }

  private func parseCLI(_ args: [String]) throws -> ExportHEICCommand {
    guard
      let cmd = try ExportHEICCommand.parseAsRoot(args) as? ExportHEICCommand
    else {
      throw NSError(domain: "Test", code: 1)
    }
    return cmd
  }

  private func makePatternImage(
    width: Int,
    height: Int,
    colorSpaceName: CFString,
    peakScale: Float
  ) -> CIImage {
    let cs = CGColorSpace(name: colorSpaceName)!
    var pixels = [Float](repeating: 1.0, count: width * height * 4)
    for i in stride(from: 0, to: pixels.count, by: 4) {
      pixels[i] = 0.5 * peakScale
      pixels[i + 1] = 0.3 * peakScale
      pixels[i + 2] = 0.2
      pixels[i + 3] = 1.0
    }
    let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
    return CIImage(
      bitmapData: data,
      bytesPerRow: width * 16,
      size: CGSize(width: width, height: height),
      format: .RGBAf,
      colorSpace: cs)
  }

  private func primaryDepth(of url: URL) throws -> Int {
    let properties = try primaryProperties(of: url)
    return try XCTUnwrap(properties[kCGImagePropertyDepth] as? Int)
  }

  private func primaryProperties(of url: URL) throws -> [CFString: Any] {
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
        as? [CFString: Any])
  }

  private func gainMapDescription(
    of url: URL
  ) throws -> (width: Int, height: Int)? {
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    guard
      let auxiliary = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
        source,
        0,
        kCGImageAuxiliaryDataTypeISOGainMap) as? [CFString: Any],
      let desc = auxiliary[kCGImageAuxiliaryDataInfoDataDescription]
        as? [CFString: Any]
    else {
      return nil
    }
    return (
      width: try XCTUnwrap(desc["Width" as CFString] as? Int),
      height: try XCTUnwrap(desc["Height" as CFString] as? Int)
    )
  }
}
