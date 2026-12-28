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

  func testParsesSDRHDRAndGainMapOptions() throws {
    let sdrCmd = try parseCLI([
      "--quality", "0.75",
      "--output-bit-depth", "8",
      "--sdr-from", "primary.tif",
      "output.heic",
    ])
    XCTAssertEqual(sdrCmd.sdrFrom, "primary.tif")
    XCTAssertNil(sdrCmd.hdrFrom)
    XCTAssertEqual(sdrCmd.outputPath, "output.heic")

    let adaptiveCmd = try parseCLI([
      "--quality=0.75",
      "--output-bit-depth", "10",
      "--gain-map-quality", "0.45",
      "--gain-map-subsample-factor", "2",
      "--gain-map-base-offset", "0.1",
      "--gain-map-alternate-offset", "0.02",
      "--sdr-from", "sdr.tif",
      "--hdr-from", "hdr.tif",
      "output.heic",
    ])
    XCTAssertEqual(adaptiveCmd.sdrFrom, "sdr.tif")
    XCTAssertEqual(adaptiveCmd.hdrFrom, "hdr.tif")
    XCTAssertEqual(adaptiveCmd.gainMapQuality, 0.45)
    XCTAssertEqual(adaptiveCmd.gainMapSubsampleFactor, 2)
    XCTAssertEqual(adaptiveCmd.gainMapBaseOffset, 0.1)
    XCTAssertEqual(adaptiveCmd.gainMapAlternateOffset, 0.02)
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
    XCTAssertThrowsError(
      try parseCLI([
        "--size-limit", "100000",
        "--min-quality", "0.9",
        "--max-quality", "0.2",
        "--sdr-from", "sdr.tif",
        "output.heic",
      ]))
    XCTAssertThrowsError(
      try parseCLI([
        "--quality", "0.8",
        "--size-limit", "100000",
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
      "--gain-map-subsample-factor", "2",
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
    XCTAssertEqual(json["outputBitDepth"] as? Int, 10)
    XCTAssertEqual(json["sizeLimit"] as? Int, 250_000)
    XCTAssertEqual(
      json["sizeLimitAccuracy"] as? Double ?? 0,
      0.85,
      accuracy: 1e-6)
    XCTAssertEqual(json["minQuality"] as? Double ?? 0, 0.15, accuracy: 1e-6)
    XCTAssertEqual(json["maxQuality"] as? Double ?? 0, 0.92, accuracy: 1e-6)
    XCTAssertEqual(json["gainMapSubsampleFactor"] as? Int, 2)
    XCTAssertEqual(json["verbose"] as? Bool, true)
    XCTAssertNil(json["outputColorSpace"])
  }

  func testAutoGainMapPolicySwitchesAtZeroPointFiftyFive() {
    let lowLarge = AutoGainMapPolicy.resolve(
      forPrimaryQuality: 0.40,
      minDimension: 2000)
    XCTAssertEqual(lowLarge.subsampleFactor, 2)
    XCTAssertEqual(lowLarge.gainMapQuality, 0.38, accuracy: 1e-6)

    let edgeBelow = AutoGainMapPolicy.resolve(
      forPrimaryQuality: 0.54,
      minDimension: 2000)
    XCTAssertEqual(edgeBelow.subsampleFactor, 2)
    XCTAssertEqual(edgeBelow.gainMapQuality, 0.50, accuracy: 1e-6)

    let edgeAbove = AutoGainMapPolicy.resolve(
      forPrimaryQuality: 0.55,
      minDimension: 2000)
    XCTAssertEqual(edgeAbove.subsampleFactor, 1)
    XCTAssertEqual(edgeAbove.gainMapQuality, 0.40, accuracy: 1e-6)

    let smallImage = AutoGainMapPolicy.resolve(
      forPrimaryQuality: 0.30,
      minDimension: 512)
    XCTAssertEqual(smallImage.subsampleFactor, 1)

    let overridden = AutoGainMapPolicy.resolve(
      forPrimaryQuality: 0.80,
      minDimension: 2000,
      overrides: HEIFGainMapOptions(quality: 0.35, subsampleFactor: 4))
    XCTAssertEqual(overridden.subsampleFactor, 4)
    XCTAssertEqual(overridden.gainMapQuality, 0.35, accuracy: 1e-6)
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

  func testWritesAdaptiveHDRAcrossSameAndCrossGamutWithHighPSNR() throws {
    let p3SDR = makePatternImage(
      width: 128,
      height: 96,
      colorSpaceName: CGColorSpace.displayP3,
      peakScale: 1.0)
    let p3HDR = makePatternImage(
      width: 128,
      height: 96,
      colorSpaceName: CGColorSpace.extendedLinearDisplayP3,
      peakScale: 4.0)
    let sameGamutURL = temporaryDirectory.appendingPathComponent("p3-hdr.heic")
    try writeHEIF(
      HEIFEncodingRequest(
        representation: .adaptiveHDR(sdrPrimary: p3SDR, hdrAlternate: p3HDR),
        outputBitDepth: .ten),
      to: sameGamutURL,
      quality: 0.85,
      verbose: false)

    let p3Props = try primaryProperties(of: sameGamutURL)
    XCTAssertTrue(
      (p3Props[kCGImagePropertyProfileName] as? String ?? "")
        .localizedCaseInsensitiveContains("P3"))
    XCTAssertGreaterThan(
      try hdrPSNR(candidate: sameGamutURL, reference: p3HDR),
      38.0)

    let srgbBase = makePatternImage(
      width: 128,
      height: 96,
      colorSpaceName: CGColorSpace.sRGB,
      peakScale: 1.0)
    let crossURL = temporaryDirectory.appendingPathComponent("cross-hdr.heic")
    try writeHEIF(
      HEIFEncodingRequest(
        representation: .adaptiveHDR(sdrPrimary: srgbBase, hdrAlternate: p3HDR),
        outputBitDepth: .ten),
      to: crossURL,
      quality: 0.85,
      verbose: false)

    let crossGainMap = try XCTUnwrap(gainMapDescription(of: crossURL))
    XCTAssertEqual(crossGainMap.baseColorIsWorking, false)
    XCTAssertGreaterThan(
      try hdrPSNR(candidate: crossURL, reference: p3HDR),
      38.0)
  }

  func testTiledOddDimensionAdaptiveHDRSubsamplesAndCompressesGainMap() throws {
    let sdr = makePatternImage(
      width: 1425,
      height: 1051,
      colorSpaceName: CGColorSpace.sRGB,
      peakScale: 1.0)
    let hdr = makePatternImage(
      width: 1425,
      height: 1051,
      colorSpaceName: CGColorSpace.extendedLinearSRGB,
      peakScale: 5.0)
    let encoder = HEIFEncoder(
      HEIFEncodingRequest(
        representation: .adaptiveHDR(sdrPrimary: sdr, hdrAlternate: hdr),
        outputBitDepth: .ten))

    let lowURL = temporaryDirectory.appendingPathComponent("tiled-low.heic")
    try encoder.write(to: lowURL, quality: 0.40, verbose: false)
    let lowGM = try XCTUnwrap(gainMapDescription(of: lowURL))
    XCTAssertEqual(lowGM.width, 712)
    XCTAssertEqual(lowGM.height, 525)
    XCTAssertEqual(lowGM.pixelFormat, fourCC("420f"))

    let highURL = temporaryDirectory.appendingPathComponent("tiled-high.heic")
    try encoder.write(to: highURL, quality: 0.85, verbose: false)
    let highGM = try XCTUnwrap(gainMapDescription(of: highURL))
    XCTAssertEqual(highGM.width, 1425)
    XCTAssertEqual(highGM.height, 1051)

    let lowSize = try XCTUnwrap(
      lowURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    let highSize = try XCTUnwrap(
      highURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    XCTAssertLessThan(lowSize * 2, highSize)
  }

  func testSupportsAsymmetricOffsetsMetadataAndSizeLimit() throws {
    let metadata = CGImageMetadataCreateMutable()
    XCTAssertTrue(
      CGImageMetadataSetValueWithPath(
        metadata,
        nil,
        "xmp:Label" as CFString,
        "LRExportHEIC metadata test" as CFString))
    XCTAssertTrue(
      CGImageMetadataSetValueWithPath(
        metadata,
        nil,
        "dc:format" as CFString,
        "image/tiff" as CFString))

    let sdr = makePatternImage(
      width: 256,
      height: 192,
      colorSpaceName: CGColorSpace.sRGB,
      peakScale: 1.0)
    let hdr = makePatternImage(
      width: 256,
      height: 192,
      colorSpaceName: CGColorSpace.extendedLinearSRGB,
      peakScale: 4.5)
    let request = HEIFEncodingRequest(
      representation: .adaptiveHDR(sdrPrimary: sdr, hdrAlternate: hdr),
      outputBitDepth: .eight,
      gainMapOptions: HEIFGainMapOptions(
        baseOffset: 0.1,
        alternateOffset: 0.02),
      sourceMetadata: metadata)

    let outputURL = temporaryDirectory.appendingPathComponent("limited.heic")
    try writeSizeLimitedHEIF(
      request,
      to: outputURL,
      withSizeLimit: 40_000,
      withSizeLimitAccuracy: 0.8,
      withinRange: 0.1...0.9,
      verbose: false)

    XCTAssertEqual(try primaryDepth(of: outputURL), 8)
    XCTAssertNotNil(try gainMapDescription(of: outputURL))
    let fileSize = try XCTUnwrap(
      outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    XCTAssertLessThanOrEqual(fileSize, 40_000)

    let outputMetadata = try primaryMetadata(of: outputURL)
    XCTAssertEqual(
      CGImageMetadataCopyStringValueWithPath(
        outputMetadata,
        nil,
        "xmp:Label" as CFString) as String?,
      "LRExportHEIC metadata test")
    XCTAssertEqual(
      CGImageMetadataCopyStringValueWithPath(
        outputMetadata,
        nil,
        "dc:format" as CFString) as String?,
      "image/heic")
  }

  func testRejectsMismatchedAdaptiveHDRGeometry() throws {
    let outputURL = temporaryDirectory.appendingPathComponent("mismatch.heic")
    let sdr = CIImage(color: .red).cropped(
      to: CGRect(x: 0, y: 0, width: 64, height: 48))
    let hdr = CIImage(color: .white).cropped(
      to: CGRect(x: 0, y: 0, width: 32, height: 24))
    let request = HEIFEncodingRequest(
      representation: .adaptiveHDR(
        sdrPrimary: sdr,
        hdrAlternate: hdr),
      outputBitDepth: .ten)

    XCTAssertThrowsError(
      try writeHEIF(
        request,
        to: outputURL,
        quality: 0.9,
        verbose: false))
  }

  func testFailedEncodePreservesExistingDestination() throws {
    let outputURL = temporaryDirectory.appendingPathComponent("existing.heic")
    let originalData = Data("existing file".utf8)
    try originalData.write(to: outputURL)
    let request = HEIFEncodingRequest(
      representation: .sdr(CIImage.empty()),
      outputBitDepth: .eight)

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

  private func makePatternImage(
    width: Int,
    height: Int,
    colorSpaceName: CFString,
    peakScale: Float
  ) -> CIImage {
    let cs = CGColorSpace(name: colorSpaceName)!
    var pixels = [Float](repeating: 1.0, count: width * height * 4)
    for y in 0..<height {
      let fy = Float(y) / Float(max(height - 1, 1))
      for x in 0..<width {
        let fx = Float(x) / Float(max(width - 1, 1))
        let isHighlight = (x > width / 3 && x < 2 * width / 3 && y < height / 2)
        let boost: Float = isHighlight ? peakScale : 0.8
        let idx = (y * width + x) * 4
        pixels[idx] = fx * boost
        pixels[idx + 1] = fy * (isHighlight ? peakScale * 0.6 : 0.5)
        pixels[idx + 2] = (1.0 - fx) * 0.6
        pixels[idx + 3] = 1.0
      }
    }
    let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
    return CIImage(
      bitmapData: data,
      bytesPerRow: width * 16,
      size: CGSize(width: width, height: height),
      format: .RGBAf,
      colorSpace: cs)
  }

  private func hdrPSNR(candidate url: URL, reference: CIImage) throws -> Double {
    let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
    let decoded = try XCTUnwrap(
      CIImage(
        contentsOf: url,
        options: [.expandToHDR: true, .toneMapHDRtoSDR: false]))
    let w = Int(reference.extent.width.rounded())
    let h = Int(reference.extent.height.rounded())
    var candBuf = [UInt16](repeating: 0, count: w * h * 4)
    var refBuf = [UInt16](repeating: 0, count: w * h * 4)
    let bounds = CGRect(x: 0, y: 0, width: w, height: h)
    candBuf.withUnsafeMutableBytes {
      context.render(
        decoded,
        toBitmap: $0.baseAddress!,
        rowBytes: w * 8,
        bounds: bounds,
        format: .RGBA16,
        colorSpace: pq)
    }
    refBuf.withUnsafeMutableBytes {
      context.render(
        reference,
        toBitmap: $0.baseAddress!,
        rowBytes: w * 8,
        bounds: bounds,
        format: .RGBA16,
        colorSpace: pq)
    }
    var mse = 0.0
    for i in 0..<(w * h) {
      let base = i * 4
      for c in 0..<3 {
        let diff =
          (Double(candBuf[base + c]) - Double(refBuf[base + c])) / 65535.0
        mse += diff * diff
      }
    }
    mse /= Double(w * h * 3)
    return mse > 0 ? -10.0 * log10(mse) : 99.0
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
  ) throws -> (
    width: Int,
    height: Int,
    pixelFormat: UInt32,
    baseColorIsWorking: Bool?
  )? {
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
    var baseColorIsWorking: Bool?
    if let metaVal = auxiliary[kCGImageAuxiliaryDataInfoMetadata],
      CFGetTypeID(metaVal as CFTypeRef) == CGImageMetadataGetTypeID()
    {
      let meta = metaVal as! CGImageMetadata
      if let str = CGImageMetadataCopyStringValueWithPath(
        meta,
        nil,
        "HDRToneMap:BaseColorIsWorkingColor" as CFString) as String?
      {
        baseColorIsWorking = (str as NSString).boolValue
      }
    }
    return (
      width: try XCTUnwrap(description["Width" as CFString] as? Int),
      height: try XCTUnwrap(description["Height" as CFString] as? Int),
      pixelFormat: try XCTUnwrap(
        (description["PixelFormat" as CFString] as? NSNumber)?.uint32Value),
      baseColorIsWorking: baseColorIsWorking
    )
  }

  private func primaryMetadata(of url: URL) throws -> CGImageMetadata {
    let source = try imageSource(for: url)
    return try XCTUnwrap(
      CGImageSourceCopyMetadataAtIndex(source, 0, nil))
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
