import CoreImage
import Foundation
import ImageIO
import XCTest

#if SWIFT_PACKAGE
  @testable import ConvertToHeic
  import HEIFEncoding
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

  func testParsesSDRHDRAndColorSpaceOptions() throws {
    let sdrCmd = try parseCLI([
      "--quality", "0.75",
      "--output-bit-depth", "8",
      "--output-color-space", "DisplayP3",
      "--sdr-from", "primary.tif",
      "output.heic",
    ])
    XCTAssertEqual(sdrCmd.sdrFrom, "primary.tif")
    XCTAssertNil(sdrCmd.hdrFrom)
    XCTAssertEqual(sdrCmd.outputColorSpace, "DisplayP3")
    XCTAssertEqual(sdrCmd.outputPath, "output.heic")

    let hdrCmd = try parseCLI([
      "--quality=0.75",
      "--output-color-space", "DisplayP3_PQ",
      "--hdr-from", "hdr.tif",
      "output.heic",
    ])
    XCTAssertNil(hdrCmd.sdrFrom)
    XCTAssertEqual(hdrCmd.hdrFrom, "hdr.tif")
    XCTAssertEqual(hdrCmd.outputColorSpace, "DisplayP3_PQ")
  }

  func testRejectsMissingRenditionAndInvalidFlags() throws {
    XCTAssertThrowsError(
      try parseCLI([
        "--quality", "0.75",
        "output.heic",
      ]))
    XCTAssertThrowsError(
      try parseCLI([
        "--unknown-flag",
        "output.heic",
      ]))
    XCTAssertThrowsError(
      try parseCLI([
        "--size-limit", "100000",
        "--min-quality", "0.9",
        "--max-quality", "0.2",
        "--sdr-from", "sdr.tif",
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
      "--output-color-space", "DisplayP3",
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
    XCTAssertNil(json["hdrFrom"])
    XCTAssertEqual(json["outputPath"] as? String, outputURL.path)
    XCTAssertEqual(json["outputColorSpace"] as? String, "DisplayP3")
    XCTAssertEqual(json["outputBitDepth"] as? Int, 10)
    XCTAssertEqual(json["sizeLimit"] as? Int, 250_000)
    XCTAssertEqual(
      json["sizeLimitAccuracy"] as? Double ?? 0,
      0.85,
      accuracy: 1e-6)
    XCTAssertEqual(json["minQuality"] as? Double ?? 0, 0.15, accuracy: 1e-6)
    XCTAssertEqual(json["maxQuality"] as? Double ?? 0, 0.92, accuracy: 1e-6)
    XCTAssertEqual(json["verbose"] as? Bool, true)
  }

  func testWritesEightAndTenBitHEIF() throws {
    let out8 = temporaryDirectory.appendingPathComponent("sdr-8.heic")
    try writeHEIF(
      try makeRequest(outputBitDepth: .eight),
      to: out8,
      quality: 0.9,
      verbose: false)
    XCTAssertEqual(try primaryDepth(of: out8), 8)
    XCTAssertNil(try gainMapDescription(of: out8))

    let out10 = temporaryDirectory.appendingPathComponent("sdr-10.heic")
    try writeHEIF(
      try makeRequest(outputBitDepth: .ten),
      to: out10,
      quality: 0.9,
      verbose: false)
    XCTAssertEqual(try primaryDepth(of: out10), 10)
    XCTAssertNil(try gainMapDescription(of: out10))
  }

  func testWritesAdaptiveHDRWithRGBGainMap() throws {
    let outputURL = temporaryDirectory.appendingPathComponent("hdr.heic")
    try writeHEIF(
      try makeRequest(outputBitDepth: .ten, hdrImage: makeHDRImage()),
      to: outputURL,
      quality: 0.9,
      verbose: false)
    XCTAssertEqual(try primaryDepth(of: outputURL), 10)
    let gainMap = try XCTUnwrap(gainMapDescription(of: outputURL))
    XCTAssertEqual(gainMap.width, 64)
    XCTAssertEqual(gainMap.height, 48)
    XCTAssertEqual(gainMap.pixelFormat, fourCC("420f"))
  }

  func testFailedEncodePreservesExistingDestination() throws {
    let outputURL = temporaryDirectory.appendingPathComponent("existing.heic")
    let originalData = Data("existing file".utf8)
    try originalData.write(to: outputURL)
    let request = HEIFEncodingRequest(
      representation: .sdr(CIImage.empty()),
      outputBitDepth: .eight,
      outputColorSpace: sRGB)

    XCTAssertThrowsError(
      try writeHEIF(
        request,
        to: outputURL,
        quality: 0.9,
        verbose: false))
    XCTAssertEqual(try Data(contentsOf: outputURL), originalData)
  }

  private func parseCLI(_ args: [String]) throws -> ExportHEICCommand {
    guard
      let cmd = try ExportHEICCommand.parseAsRoot(args) as? ExportHEICCommand
    else {
      throw NSError(domain: "Test", code: 1)
    }
    return cmd
  }

  private func writeSixteenBitSDRTIFF() throws -> URL {
    let bounds = CGRect(x: 0, y: 0, width: 64, height: 48)
    let image = CIImage(
      color: CIColor(red: 0.25, green: 0.5, blue: 0.75, colorSpace: sRGB)!
    ).cropped(to: bounds)
    let sourceURL = temporaryDirectory.appendingPathComponent(
      "source-\(UUID().uuidString).tif")
    try context.writeTIFFRepresentation(
      of: image,
      to: sourceURL,
      format: .RGBA16,
      colorSpace: sRGB,
      options: [:])
    return sourceURL
  }

  private func makeSixteenBitSDRImage() throws -> CIImage {
    let sourceURL = try writeSixteenBitSDRTIFF()
    return try XCTUnwrap(CIImage(contentsOf: sourceURL))
  }

  private func makeHDRImage() -> CIImage {
    let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    let bounds = CGRect(x: 0, y: 0, width: 64, height: 48)
    return CIImage(
      color: CIColor(red: 4, green: 2, blue: 1, colorSpace: linearSRGB)!
    ).cropped(to: bounds)
  }

  private func makeRequest(
    outputBitDepth: HEIFBitDepth,
    hdrImage: CIImage? = nil
  ) throws -> HEIFEncodingRequest {
    let sdrImage = try makeSixteenBitSDRImage()
    let representation: HEIFRepresentation
    if let hdrImage {
      representation = .adaptiveHDR(
        sdrPrimary: sdrImage,
        hdrAlternate: hdrImage)
    } else {
      representation = .sdr(sdrImage)
    }
    return HEIFEncodingRequest(
      representation: representation,
      outputBitDepth: outputBitDepth,
      outputColorSpace: sRGB)
  }

  private func primaryDepth(of url: URL) throws -> Int {
    let properties = try primaryProperties(of: url)
    return try XCTUnwrap(properties[kCGImagePropertyDepth] as? Int)
  }

  private func primaryProperties(of url: URL) throws -> [CFString: Any] {
    let source = try imageSource(for: url)
    return try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
        as? [CFString: Any])
  }

  private func gainMapDescription(
    of url: URL
  ) throws -> (width: Int, height: Int, pixelFormat: UInt32)? {
    let source = try imageSource(for: url)
    guard
      let auxiliary = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
        source,
        0,
        kCGImageAuxiliaryDataTypeISOGainMap) as? [CFString: Any]
    else {
      return nil
    }
    let description = try XCTUnwrap(
      auxiliary[kCGImageAuxiliaryDataInfoDataDescription]
        as? [CFString: Any])
    return (
      width: try XCTUnwrap(description["Width" as CFString] as? Int),
      height: try XCTUnwrap(description["Height" as CFString] as? Int),
      pixelFormat: try XCTUnwrap(
        (description["PixelFormat" as CFString] as? NSNumber)?.uint32Value)
    )
  }

  private func imageSource(for url: URL) throws -> CGImageSource {
    return try XCTUnwrap(
      CGImageSourceCreateWithURL(url as CFURL, nil),
      "Could not open image at \(url.path)")
  }

  private func fourCC(_ text: String) -> UInt32 {
    return text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
  }
}
