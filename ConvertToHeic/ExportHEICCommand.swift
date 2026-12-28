import ArgumentParser
import CoreImage
import Foundation
import ImageIO

#if SWIFT_PACKAGE
  import HEIFEncoding
#endif

enum ExportHEICError: Error, CustomStringConvertible {
  case couldNotReadImage(String)

  var description: String {
    switch self {
    case .couldNotReadImage(let path):
      return "Could not read image file: \(path)"
    }
  }
}

struct ExportHEICCommand: ParsableCommand, Encodable {
  static let configuration = CommandConfiguration(
    commandName: "ConvertToHeic",
    abstract: "Export authored SDR and HDR renditions as HEIC."
  )

  private static let allowedColorSpaceNames: [String] = [
    CGColorSpace.sRGB,
    CGColorSpace.displayP3,
    CGColorSpace.adobeRGB1998,
    CGColorSpace.itur_2020,
    CGColorSpace.rommrgb,
    CGColorSpace.itur_709_PQ,
    CGColorSpace.displayP3_PQ,
    CGColorSpace.itur_2100_PQ,
  ].map { ($0 as String).replacingOccurrences(of: "kCGColorSpace", with: "") }

  @Option(name: .long, help: "Path to the authored SDR rendition.")
  var sdrFrom: String?

  @Option(name: .long, help: "Path to the authored HDR rendition.")
  var hdrFrom: String?

  @Option(
    name: .long,
    help: "Compression quality (0.0...1.0). Mutually exclusive with --size-limit."
  )
  var quality: Double?

  @Option(
    name: .long,
    help: "Target maximum file size in bytes. Mutually exclusive with --quality."
  )
  var sizeLimit: Int64?

  @Option(
    name: .long,
    help: "Early-stop ratio for --size-limit (0.1...1.0, default: 0.9)."
  )
  var sizeLimitAccuracy: Double?

  @Option(
    name: .long,
    help: "Minimum quality used with --size-limit (0.0...1.0, default: 0.0)."
  )
  var minQuality: Double?

  @Option(
    name: .long,
    help: "Maximum quality used with --size-limit (0.0...1.0, default: 1.0)."
  )
  var maxQuality: Double?

  @Option(
    name: .long,
    help: "Output color space. Omit to infer from the primary input."
  )
  var outputColorSpace: String?

  @Option(
    name: .long,
    help: "Primary image bit depth (8 or 10; defaults to input bit depth)."
  )
  var outputBitDepth: Int?

  @Option(
    name: .long,
    help: "Write validated CLI options as JSON to this path without encoding."
  )
  var dumpOptions: String?

  @Flag(name: .long, help: "Print encoding decisions verbosely.")
  var verbose: Bool = false

  @Argument(help: "Destination HEIC path.")
  var outputPath: String

  private enum DumpKeys: String, CodingKey {
    case sdrFrom
    case hdrFrom
    case quality
    case sizeLimit
    case sizeLimitAccuracy
    case minQuality
    case maxQuality
    case outputColorSpace
    case outputBitDepth
    case verbose
    case outputPath
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: DumpKeys.self)
    try container.encodeIfPresent(sdrFrom, forKey: .sdrFrom)
    try container.encodeIfPresent(hdrFrom, forKey: .hdrFrom)
    try container.encodeIfPresent(quality, forKey: .quality)
    try container.encodeIfPresent(sizeLimit, forKey: .sizeLimit)
    try container.encodeIfPresent(sizeLimitAccuracy, forKey: .sizeLimitAccuracy)
    try container.encodeIfPresent(minQuality, forKey: .minQuality)
    try container.encodeIfPresent(maxQuality, forKey: .maxQuality)
    try container.encodeIfPresent(outputColorSpace, forKey: .outputColorSpace)
    try container.encodeIfPresent(outputBitDepth, forKey: .outputBitDepth)
    try container.encode(verbose, forKey: .verbose)
    try container.encode(outputPath, forKey: .outputPath)
  }

  mutating func validate() throws {
    if sdrFrom == nil && hdrFrom == nil {
      throw ValidationError("One of --sdr-from, --hdr-from must be specified")
    }
    if let quality {
      guard (0.0...1.0).contains(quality) else {
        throw ValidationError("--quality must be between 0.0 and 1.0")
      }
      if sizeLimit != nil {
        throw ValidationError("--quality cannot be used with --size-limit")
      }
      if minQuality != nil {
        throw ValidationError("--quality cannot be used with --min-quality")
      }
      if maxQuality != nil {
        throw ValidationError("--quality cannot be used with --max-quality")
      }
      if sizeLimitAccuracy != nil {
        throw ValidationError(
          "--quality cannot be used with --size-limit-accuracy")
      }
    } else if let sizeLimit {
      guard sizeLimit >= 1 else {
        throw ValidationError("--size-limit must be at least 1")
      }
    } else {
      throw ValidationError("One of --quality, --size-limit must be specified")
    }

    if let acc = sizeLimitAccuracy, !(0.1...1.0).contains(acc) {
      throw ValidationError("--size-limit-accuracy must be between 0.1 and 1.0")
    }
    if let minQ = minQuality, !(0.0...1.0).contains(minQ) {
      throw ValidationError("--min-quality must be between 0.0 and 1.0")
    }
    if let maxQ = maxQuality, !(0.0...1.0).contains(maxQ) {
      throw ValidationError("--max-quality must be between 0.0 and 1.0")
    }
    if let minQ = minQuality, let maxQ = maxQuality, minQ > maxQ {
      throw ValidationError("--min-quality must not exceed --max-quality")
    }
    if let cs = outputColorSpace, !Self.allowedColorSpaceNames.contains(cs) {
      throw ValidationError("Unsupported --output-color-space \(cs)")
    }
    if let depth = outputBitDepth, depth != 8 && depth != 10 {
      throw ValidationError("--output-bit-depth must be 8 or 10")
    }
  }

  mutating func run() throws {
    if let dumpPath = dumpOptions {
      let jsonEncoder = JSONEncoder()
      jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try jsonEncoder.encode(self).write(
        to: URL(fileURLWithPath: dumpPath),
        options: .atomic)
      return
    }

    let sdrURL = sdrFrom.map(URL.init(fileURLWithPath:))
    let hdrURL = hdrFrom.map(URL.init(fileURLWithPath:))
    let outputURL = URL(fileURLWithPath: outputPath)

    let sdrImage = try sdrURL.map {
      try Self.requireImage(Self.readSDRImage(from: $0), at: $0)
    }
    let hdrImage = try hdrURL.map {
      try Self.requireImage(Self.readHDRImage(from: $0), at: $0)
    }

    let primaryImage = sdrImage ?? hdrImage!
    let sourceBitDepth = primaryImage.properties["Depth"] as? Int ?? 8
    let resolvedBitDepth = HEIFBitDepth(
      rawValue: outputBitDepth ?? (sourceBitDepth > 8 ? 10 : 8))!
    let explicitColorSpace = outputColorSpace.flatMap {
      CGColorSpace(name: "kCGColorSpace\($0)" as CFString)
    }

    let representation: HEIFRepresentation
    let resolvedColorSpace: CGColorSpace
    switch (sdrImage, hdrImage) {
    case (.some(let sdr), .none):
      representation = .sdr(sdr)
      resolvedColorSpace =
        explicitColorSpace
        ?? sdr.colorSpace
        ?? CGColorSpace(name: CGColorSpace.sRGB)!
    case (.none, .some(let hdr)):
      representation = .hdr(hdr)
      resolvedColorSpace =
        explicitColorSpace
        ?? hdr.colorSpace.flatMap(Self.hdrOutputColorSpace)
        ?? CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
    case (.some(let sdr), .some(let hdr)):
      representation = .adaptiveHDR(sdrPrimary: sdr, hdrAlternate: hdr)
      resolvedColorSpace =
        explicitColorSpace
        ?? sdr.colorSpace
        ?? CGColorSpace(name: CGColorSpace.sRGB)!
    case (.none, .none):
      preconditionFailure("Validation accepted missing input renditions")
    }

    let request = HEIFEncodingRequest(
      representation: representation,
      outputBitDepth: resolvedBitDepth,
      outputColorSpace: resolvedColorSpace,
      sourceMetadata: Self.readMetadata(from: sdrURL ?? hdrURL!))

    if let quality {
      try writeHEIF(
        request,
        to: outputURL,
        quality: quality,
        verbose: verbose)
    } else {
      try writeSizeLimitedHEIF(
        request,
        to: outputURL,
        withSizeLimit: sizeLimit!,
        withSizeLimitAccuracy: sizeLimitAccuracy ?? 0.9,
        withinRange: (minQuality ?? 0)...(maxQuality ?? 1),
        verbose: verbose)
    }
  }

  private static func readSDRImage(from url: URL) -> CIImage? {
    CIImage(contentsOf: url)
  }

  private static func readHDRImage(from url: URL) -> CIImage? {
    CIImage(
      contentsOf: url,
      options: [
        .expandToHDR: true,
        .toneMapHDRtoSDR: false,
      ])
  }

  private static func readMetadata(from url: URL) -> CGImageMetadata? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      return nil
    }
    return CGImageSourceCopyMetadataAtIndex(source, 0, nil)
  }

  private static func hdrOutputColorSpace(
    for inputColorSpace: CGColorSpace
  ) -> CGColorSpace? {
    let name = String(describing: inputColorSpace.name).lowercased()
    if name.contains("display p3") || name.contains("p3") {
      return CGColorSpace(name: CGColorSpace.displayP3_PQ)
    }
    if name.contains("srgb") || name.contains("709") {
      return CGColorSpace(name: CGColorSpace.itur_709_PQ)
    }
    return CGColorSpace(name: CGColorSpace.itur_2100_PQ)
  }

  private static func requireImage(
    _ image: CIImage?,
    at url: URL
  ) throws -> CIImage {
    guard let image else {
      throw ExportHEICError.couldNotReadImage(url.path)
    }
    return image
  }
}
