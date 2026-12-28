import CoreImage
import Foundation
import ImageIO

/// Stateful HEIF encoder for one `HEIFEncodingRequest`.
///
/// Convention across `HEIFEncoding`:
/// - `encode...` methods return compressed `Data` in memory without touching disk.
/// - `write...` methods atomically persist the finished container to a `URL`.
///
/// Reusing one `HEIFEncoder` across `--size-limit` binary-search steps shares a
/// single `CIContext` and caches prepared RGB gain-map pixel buffers per
/// spatial subsample factor.
public final class HEIFEncoder {
  private let request: HEIFEncodingRequest
  private let context = CIContext()
  private var cachedGainMaps: [Int: PreparedGainMap] = [:]

  public init(_ request: HEIFEncodingRequest) {
    self.request = request
  }

  /// Encodes the complete HEIF container (including any ISO gain map and merged
  /// EXIF/XMP metadata) in memory.
  ///
  /// Apple ImageIO's high-level `.hdrImage` path locks Adaptive HDR exports to
  /// a 1:1 RGB gain map at `quality >= 0.90` with `offset = 1e-5`, turning dark
  /// sensor noise into multi-megabyte HEVC bitstreams. Instead, we hardware-encode
  /// the primary and gain-map streams independently into `Data`, mux the ISO
  /// 21496-1 `tmap` and `altr` boxes in memory, and pass the result through
  /// `CGImageDestinationCopyImageSource` to attach metadata without re-encoding.
  public func encode(quality: Double, verbose: Bool) throws -> Data {
    guard (0...1).contains(quality) else {
      throw HEIFEncodingError.invalidCompressionQuality(quality)
    }
    try validateGainMapOptions(request.gainMapOptions)

    let outputColorSpace: CGColorSpace
    let isHDR: Bool
    let rawContainer: Data

    switch request.representation {
    case .sdr(let image):
      outputColorSpace = ColorSpaceResolver.resolveOutputColorSpace(
        for: request.representation)
      isHDR = false
      rawContainer = try encodeCoreImageHEIF(
        image,
        outputBitDepth: request.outputBitDepth,
        outputColorSpace: outputColorSpace,
        quality: quality,
        context: context)

    case .hdr(let image):
      outputColorSpace = ColorSpaceResolver.resolveOutputColorSpace(
        for: request.representation)
      isHDR = true
      rawContainer = try encodeCoreImageHEIF(
        image,
        outputBitDepth: request.outputBitDepth,
        outputColorSpace: outputColorSpace,
        quality: quality,
        context: context)

    case .adaptiveHDR(let sdrPrimary, let hdrAlternate):
      guard sdrPrimary.extent.size == hdrAlternate.extent.size else {
        throw HEIFEncodingError.imageDimensionsDoNotMatch(
          sdrPrimary.extent.size,
          hdrAlternate.extent.size)
      }
      let plan = ColorSpaceResolver.resolveAdaptiveHDRPlan(
        sdrColorSpace: sdrPrimary.colorSpace,
        hdrColorSpace: hdrAlternate.colorSpace)
      outputColorSpace = plan.primaryColorSpace
      isHDR = true

      let minDim = Int(
        min(sdrPrimary.extent.width, sdrPrimary.extent.height).rounded())
      let gmPolicy = AutoGainMapPolicy.resolve(
        forPrimaryQuality: quality,
        minDimension: minDim,
        overrides: request.gainMapOptions)

      let primaryData = try encodeCoreImageHEIF(
        sdrPrimary,
        outputBitDepth: request.outputBitDepth,
        outputColorSpace: outputColorSpace,
        quality: quality,
        context: context)

      let preparedGainMap: PreparedGainMap
      if let cached = cachedGainMaps[gmPolicy.subsampleFactor] {
        preparedGainMap = cached
      } else {
        let computed = try GainMapGenerator.prepare(
          sdr: sdrPrimary,
          hdr: hdrAlternate,
          workingLinearSpace: plan.workingLinearSpace,
          useBaseColorSpace: plan.useBaseColorSpace,
          subsampleFactor: gmPolicy.subsampleFactor,
          baseOffset: request.gainMapOptions.baseOffset,
          alternateOffset: request.gainMapOptions.alternateOffset)
        cachedGainMaps[gmPolicy.subsampleFactor] = computed
        preparedGainMap = computed
      }

      let gainMapData = try GainMapGenerator.encode(
        preparedGainMap,
        quality: gmPolicy.gainMapQuality,
        context: context)

      rawContainer = try ISOBMFFGainMapMuxer.mux(
        primaryHEIC: primaryData,
        gainMapHEIC: gainMapData,
        toneMapPayload: preparedGainMap.toneMapPayload,
        alternateNCLX: plan.alternateNCLX)

      if verbose {
        print(
          "Gain map: 1/\(gmPolicy.subsampleFactor)x "
            + "(\(preparedGainMap.width)x\(preparedGainMap.height)), "
            + "quality=\(String(format: "%.3f", gmPolicy.gainMapQuality)), "
            + "useBaseColorSpace=\(plan.useBaseColorSpace)")
      }
    }

    let finalData: Data
    if let sourceMetadata = request.sourceMetadata {
      finalData = try mergeMetadata(into: rawContainer, merging: sourceMetadata)
    } else {
      finalData = rawContainer
    }

    if case .adaptiveHDR = request.representation {
      try verifyGainMapPresence(in: finalData)
    }

    if verbose {
      print("Output Quality: \(quality)")
      print("Output color space: \(outputColorSpace)")
      print("Output bit depth: \(request.outputBitDepth.rawValue)")
      print("Output HDR: \(isHDR)")
    }
    return finalData
  }

  public func write(
    to url: URL,
    quality: Double,
    verbose: Bool
  ) throws {
    let data = try encode(quality: quality, verbose: verbose)
    if verbose {
      print("Output URL: \(url)")
    }
    try data.write(to: url, options: .atomic)
  }

  private func validateGainMapOptions(_ options: HEIFGainMapOptions) throws {
    if let gmQ = options.quality, !(0...1).contains(gmQ) {
      throw HEIFEncodingError.invalidCompressionQuality(gmQ)
    }
    if let factor = options.subsampleFactor, ![1, 2, 4].contains(factor) {
      throw HEIFEncodingError.invalidGainMapSubsampleFactor(factor)
    }
    if !options.baseOffset.isFinite || options.baseOffset <= 0 {
      throw HEIFEncodingError.invalidGainMapOffset(options.baseOffset)
    }
    if !options.alternateOffset.isFinite || options.alternateOffset <= 0 {
      throw HEIFEncodingError.invalidGainMapOffset(options.alternateOffset)
    }
  }
}

/// Encodes and atomically writes a supported SDR, native-HDR, or adaptive-HDR
/// HEIF file.
public func writeHEIF(
  _ request: HEIFEncodingRequest,
  to url: URL,
  quality: Double,
  verbose: Bool
) throws {
  try HEIFEncoder(request).write(to: url, quality: quality, verbose: verbose)
}

/// Losslessly copies an in-memory HEIF container while merging source EXIF/XMP
/// metadata. ImageIO converts TIFF orientation and XMP tags into HEIF items
/// (`Exif`, `mime`, `irot`, `cdsc`) while preserving our custom gain-map tiles,
/// `tmap` payload, and `altr` group byte-for-byte.
private func mergeMetadata(
  into containerData: Data,
  merging metadata: CGImageMetadata
) throws -> Data {
  guard
    let source = CGImageSourceCreateWithData(containerData as CFData, nil),
    let sourceType = CGImageSourceGetType(source),
    let outputData = CFDataCreateMutable(kCFAllocatorDefault, 0),
    let destination = CGImageDestinationCreateWithData(
      outputData,
      sourceType,
      1,
      nil)
  else {
    throw HEIFEncodingError.metadataCopyFailed(
      "could not open encoded HEIF buffer")
  }

  guard
    let outputMetadata = CGImageMetadataCreateMutableCopy(metadata),
    CGImageMetadataSetValueWithPath(
      outputMetadata,
      nil,
      "dc:format" as CFString,
      "image/heic" as CFString)
  else {
    throw HEIFEncodingError.metadataCopyFailed("could not set dc:format")
  }

  let options: [CFString: Any] = [
    kCGImageDestinationMetadata: outputMetadata,
    kCGImageDestinationMergeMetadata: true,
  ]
  var unmanagedError: Unmanaged<CFError>?
  guard
    CGImageDestinationCopyImageSource(
      destination,
      source,
      options as CFDictionary,
      &unmanagedError)
  else {
    let reason =
      unmanagedError?.takeRetainedValue().localizedDescription
      ?? "ImageIO did not provide an error"
    throw HEIFEncodingError.metadataCopyFailed(reason)
  }
  return outputData as Data
}

/// Confirms ImageIO can parse back the ISO gain-map auxiliary item before any
/// output file is written or replaced, guarding against future OS drift.
private func verifyGainMapPresence(in data: Data) throws {
  guard
    let source = CGImageSourceCreateWithData(data as CFData, nil),
    CGImageSourceCopyAuxiliaryDataInfoAtIndex(
      source,
      0,
      kCGImageAuxiliaryDataTypeISOGainMap) != nil
  else {
    throw HEIFEncodingError.gainMapAuthoringFailed(
      "Output container failed ImageIO ISO gain-map verification")
  }
}

private func encodeCoreImageHEIF(
  _ image: CIImage,
  outputBitDepth: HEIFBitDepth,
  outputColorSpace: CGColorSpace,
  quality: Double,
  context: CIContext
) throws -> Data {
  guard image.extent.width >= 1, image.extent.height >= 1 else {
    throw HEIFEncodingError.invalidImageGeometry(image.extent.size)
  }
  let options: [CIImageRepresentationOption: Any] = [
    kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption:
      quality
  ]

  switch outputBitDepth {
  case .eight:
    guard
      let data = context.heifRepresentation(
        of: image,
        format: .RGBA8,
        colorSpace: outputColorSpace,
        options: options)
    else {
      throw HEIFEncodingError.primaryEncodingFailed
    }
    return data
  case .ten:
    return try context.heif10Representation(
      of: image,
      colorSpace: outputColorSpace,
      options: options)
  }
}
