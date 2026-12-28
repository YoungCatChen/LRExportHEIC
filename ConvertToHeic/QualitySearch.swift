/// Finds the highest compression quality whose encoded file size fits within
/// `maxSize`, stopping early once `[maxSize * sizeAccuracy, maxSize]` is hit.
func qualitySearch(
  byTargetFileSize maxSize: Int64,
  withAccuracy sizeAccuracy: Double,
  withinRange qualityRange: ClosedRange<Double>,
  getFileSizeByQualityFn: (Double) throws -> Int64
) rethrows -> Double {
  assert(maxSize >= 1, "Invalid argument: maxSize >= 1 is not met")
  assert(
    0 <= sizeAccuracy && sizeAccuracy <= 1,
    "Invalid argument: 0 <= sizeAccuracy <= 1 is not met")

  var minQ = qualityRange.lowerBound
  var maxQ = qualityRange.upperBound
  assert(
    0 <= minQ && minQ <= 1,
    "Invalid argument: 0 <= entire qualityRange <= 1 is not met")
  assert(
    0 <= maxQ && maxQ <= 1,
    "Invalid argument: 0 <= entire qualityRange <= 1 is not met")

  if minQ == maxQ {
    return minQ
  }

  let minSize = Int64(Double(maxSize) * sizeAccuracy)
  var qualitiesAndSizes = [(Double, Int64)]()

  var currQ = (minQ + maxQ) / 2
  var currSize = try getFileSizeByQualityFn(currQ)
  qualitiesAndSizes.append((currQ, currSize))

  if currSize > maxSize * 5 {
    let minPossibleSize = try getFileSizeByQualityFn(minQ)
    if minPossibleSize >= minSize { return minQ }
    qualitiesAndSizes.append((minQ, minPossibleSize))
  } else if currSize < minSize / 5 {
    let maxPossibleSize = try getFileSizeByQualityFn(maxQ)
    if maxPossibleSize <= maxSize { return maxQ }
    qualitiesAndSizes.append((maxQ, maxPossibleSize))
  }

  while true {
    if minSize <= currSize && currSize <= maxSize {
      return currQ
    } else if currSize < minSize {
      minQ = currQ
    } else {
      maxQ = currQ
    }

    assert(maxQ >= minQ)
    if maxQ - minQ <= 0.015 { break }

    currQ = (minQ + maxQ) / 2
    currSize = try getFileSizeByQualityFn(currQ)
    qualitiesAndSizes.append((currQ, currSize))
  }

  assert(!qualitiesAndSizes.isEmpty)

  if let bestUnderLimit =
    qualitiesAndSizes
    .filter({ $0.1 <= maxSize })
    .max(by: { $0.1 < $1.1 })
  {
    return bestUnderLimit.0
  }

  return qualitiesAndSizes.min(by: { $0.1 < $1.1 })!.0
}
