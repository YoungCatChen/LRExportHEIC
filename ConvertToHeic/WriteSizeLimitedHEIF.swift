import Foundation

#if SWIFT_PACKAGE
  import HEIFEncoding
#endif

/// Searches final compression quality in memory using one stateful `HEIFEncoder`.
///
/// Each binary-search probe runs the full in-memory encode (including `tmap`
/// muxing and EXIF/XMP merge, which adds only ~4 ms while accounting for exact
/// metadata byte overhead), caches the resulting `Data`, and writes only the
/// winning container atomically to `destinationURL`.
func writeSizeLimitedHEIF(
  _ request: HEIFEncodingRequest,
  to destinationURL: URL,
  withSizeLimit size: Int64,
  withSizeLimitAccuracy sizeAccuracy: Double,
  withinRange qualityRange: ClosedRange<Double>,
  verbose: Bool
) throws {
  let encoder = HEIFEncoder(request)
  // TODO(optimize): Retain at most two probes (the highest-quality container
  // within `size` and the lowest-quality fallback) instead of keeping all ~7
  // binary-search `Data` buffers in memory simultaneously.
  var candidatesByQuality: [Double: Data] = [:]

  func encodeAndMeasureSize(_ quality: Double) throws -> Int64 {
    let data = try encoder.encode(quality: quality, verbose: verbose)
    candidatesByQuality[quality] = data
    let byteCount = Int64(data.count)
    if verbose {
      print("Output File Size: \(byteCount)")
    }
    return byteCount
  }

  let quality = try qualitySearch(
    byTargetFileSize: size,
    withAccuracy: sizeAccuracy,
    withinRange: qualityRange,
    getFileSizeByQualityFn: encodeAndMeasureSize)

  if verbose {
    print("Chosen Output Quality: \(quality)")
    print("Output URL: \(destinationURL)")
  }

  let chosenData: Data
  if let cached = candidatesByQuality[quality] {
    chosenData = cached
  } else {
    chosenData = try encoder.encode(quality: quality, verbose: verbose)
  }
  try chosenData.write(to: destinationURL, options: .atomic)
}
