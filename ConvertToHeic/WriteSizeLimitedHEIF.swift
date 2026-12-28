import Foundation

#if SWIFT_PACKAGE
  import HEIFEncoding
#endif

/// Searches final compression quality using one immutable encoding request.
func writeSizeLimitedHEIF(
  _ request: HEIFEncodingRequest,
  to destinationURL: URL,
  withSizeLimit size: Int64,
  withSizeLimitAccuracy sizeAccuracy: Double,
  withinRange qualityRange: ClosedRange<Double>,
  verbose: Bool
) throws {
  let temporaryDirectoryURL = URL(
    fileURLWithPath: NSTemporaryDirectory(),
    isDirectory: true)
  let temporaryBaseName =
    UUID().uuidString + "-"
    + destinationURL.deletingPathExtension().lastPathComponent

  var candidateURLsByQuality = [Double: URL]()
  defer {
    for url in candidateURLsByQuality.values {
      try? FileManager.default.removeItem(at: url)
    }
  }

  func writeTempHEIFAndGetSize(_ quality: Double) throws -> Int64 {
    let candidateURL = temporaryDirectoryURL.appendingPathComponent(
      "\(temporaryBaseName)-\(quality).heif")
    try writeHEIF(
      request,
      to: candidateURL,
      quality: quality,
      verbose: verbose)
    candidateURLsByQuality[quality] = candidateURL
    let resources = try candidateURL.resourceValues(forKeys: [.fileSizeKey])
    let fileSize = Int64(resources.fileSize ?? 0)
    if verbose {
      print("Output File Size: \(fileSize)")
    }
    return fileSize
  }

  let quality = try qualitySearch(
    byTargetFileSize: size,
    withAccuracy: sizeAccuracy,
    withinRange: qualityRange,
    getFileSizeByQualityFn: writeTempHEIFAndGetSize)

  if verbose {
    print("Chosen Output Quality: \(quality)")
  }

  if let chosenURL = candidateURLsByQuality[quality] {
    if verbose {
      print("Moving \(chosenURL) to \(destinationURL)")
    }
    try replaceItem(at: destinationURL, withItemAt: chosenURL)
  } else {
    try writeHEIF(
      request,
      to: destinationURL,
      quality: quality,
      verbose: verbose)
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
