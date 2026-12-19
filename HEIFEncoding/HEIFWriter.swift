import CoreImage
import Foundation
import ImageIO

/// Encodes a supported SDR, native-HDR, or adaptive-HDR representation.
///
/// Adaptive HDR is authored in one high-level ImageIO operation. ImageIO
/// derives and compresses the RGB gain map while writing the final file, so the
/// requested quality participates in both primary and gain-map encoding.
public func writeHEIF(
  _ request: HEIFEncodingRequest,
  to url: URL,
  quality: Double,
  verbose: Bool
) throws {
  guard (0...1).contains(quality) else {
    throw HEIFEncodingError.invalidCompressionQuality(quality)
  }

  let context = CIContext()
  func temporarySibling(_ suffix: String) -> URL {
    url.deletingLastPathComponent().appendingPathComponent(
      ".\(url.lastPathComponent).\(UUID().uuidString).\(suffix)")
  }
  let encodedURL = temporarySibling("encoded.tmp")
  let finishedURL = temporarySibling("tmp")
  defer {
    try? FileManager.default.removeItem(at: encodedURL)
    try? FileManager.default.removeItem(at: finishedURL)
  }

  let primaryImage: CIImage
  let isHDR: Bool
  var options: [CIImageRepresentationOption: Any] = [:]
  switch request.representation {
  case .sdr(let image):
    primaryImage = image
    isHDR = false
  case .hdr(let image):
    primaryImage = image
    isHDR = true
  case .adaptiveHDR(let sdrPrimary, let hdrAlternate):
    guard #available(macOS 15.0, *) else {
      throw HEIFEncodingError.adaptiveHDRRequiresMacOS15
    }
    guard sdrPrimary.extent.size == hdrAlternate.extent.size else {
      throw HEIFEncodingError.imageDimensionsDoNotMatch(
        sdrPrimary.extent.size,
        hdrAlternate.extent.size)
    }
    primaryImage = sdrPrimary
    isHDR = true
    options = [
      .hdrImage: hdrAlternate,
      .hdrGainMapAsRGB: true,
      kCGImageDestinationEncodeRequest as CIImageRepresentationOption:
        kCGImageDestinationEncodeToISOGainmap,
    ]
  }

  try writeCoreImageHEIF(
    primaryImage,
    to: encodedURL,
    outputBitDepth: request.outputBitDepth,
    outputColorSpace: request.outputColorSpace,
    quality: quality,
    options: options,
    context: context)

  if let sourceMetadata = request.sourceMetadata {
    try copyHEIF(from: encodedURL, to: finishedURL, merging: sourceMetadata)
  } else {
    try FileManager.default.moveItem(at: encodedURL, to: finishedURL)
  }

  if verbose {
    print("Output URL: \(url)")
    print("Output Quality: \(quality)")
    print("Output color space: \(request.outputColorSpace)")
    print("Output bit depth: \(request.outputBitDepth.rawValue)")
    print("Output HDR: \(isHDR)")
  }
  try replaceItem(at: url, withItemAt: finishedURL)
}

/// Losslessly copies an encoded HEIF while merging the source rendition's
/// metadata. The ImageIO copy operation preserves the primary bitstream and
/// embedded gain map without rendering either image again.
private func copyHEIF(
  from sourceURL: URL,
  to destinationURL: URL,
  merging metadata: CGImageMetadata
) throws {
  guard
    let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
    let sourceType = CGImageSourceGetType(source),
    let destination = CGImageDestinationCreateWithURL(
      destinationURL as CFURL,
      sourceType,
      1,
      nil)
  else {
    throw HEIFEncodingError.metadataCopyFailed(
      "could not open \(sourceURL.path)")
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
}

private func writeCoreImageHEIF(
  _ image: CIImage,
  to url: URL,
  outputBitDepth: HEIFBitDepth,
  outputColorSpace: CGColorSpace,
  quality: Double,
  options additionalOptions: [CIImageRepresentationOption: Any],
  context: CIContext
) throws {
  var options = additionalOptions
  options[
    kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption
  ] = quality

  switch outputBitDepth {
  case .eight:
    try context.writeHEIFRepresentation(
      of: image,
      to: url,
      format: .RGBA8,
      colorSpace: outputColorSpace,
      options: options)
  case .ten:
    try context.writeHEIF10Representation(
      of: image,
      to: url,
      colorSpace: outputColorSpace,
      options: options)
  }
}

private func replaceItem(
  at destinationURL: URL,
  withItemAt sourceURL: URL
) throws {
  let fileManager = FileManager.default
  if fileManager.fileExists(atPath: destinationURL.path) {
    _ = try fileManager.replaceItemAt(
      destinationURL,
      withItemAt: sourceURL)
  } else {
    try fileManager.moveItem(at: sourceURL, to: destinationURL)
  }
}
