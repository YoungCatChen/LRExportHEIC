import CoreImage
import Foundation
import ImageIO

public enum HEIFBitDepth: Int {
  case eight = 8
  case ten = 10
}

/// Optional overrides for ISO 21496-1 gain-map authoring.
///
/// Leaving `quality` or `subsampleFactor` nil lets `AutoGainMapPolicy` pick
/// values from the primary quality curve.
public struct HEIFGainMapOptions: Equatable {
  /// Matches Adobe and UltraHDR's standard `1/64` linear offset: large enough
  /// to suppress dark sensor noise in `log2((H + k) / (S + k))`, small enough
  /// to avoid amplifying 8-bit HEVC quantization error in deep shadows.
  public static let defaultOffset: Double = 1.0 / 64.0

  public let quality: Double?
  public let subsampleFactor: Int?
  public let baseOffset: Double
  public let alternateOffset: Double

  public init(
    quality: Double? = nil,
    subsampleFactor: Int? = nil,
    baseOffset: Double = Self.defaultOffset,
    alternateOffset: Double = Self.defaultOffset
  ) {
    self.quality = quality
    self.subsampleFactor = subsampleFactor
    self.baseOffset = baseOffset
    self.alternateOffset = alternateOffset
  }
}

/// Chooses RGB gain-map spatial subsampling and HEVC quality from the primary
/// image quality.
///
/// Empirical sweeps across 5 MP, 17 MP, and 33 MP photos put the crossover at
/// `q ≈ 0.55`:
/// - At `q >= 0.55`, once `offset = 1/64` removes dark-noise snow, a full-res
///   (`1:1`) RGB gain map at moderate quality (`0.40...0.78`) takes only 8–16%
///   of the file while preserving 1–2 px silhouette edges without halos.
/// - Below `0.55` (tight `--size-limit` budgets), full-res HEVC tile/macroblock
///   headers steal bits from the SDR base, so dropping to `1/2x` wins on both
///   SDR and reconstructed HDR PSNR. Monochrome gain maps save <5% in 4:2:0
///   HEVC while losing 14+ dB on colored highlights, so we always stay RGB.
/// - Stepping `gainMapQuality` back from `0.50` (`q = 0.54`, `1/2x`) to `0.40`
///   (`q = 0.55`, `1:1`) offsets the 4x pixel jump so total size stays well-behaved
///   for 1D binary search.
struct AutoGainMapPolicy: Equatable {
  let subsampleFactor: Int
  let gainMapQuality: Double

  static func resolve(
    forPrimaryQuality quality: Double,
    minDimension: Int,
    overrides: HEIFGainMapOptions = HEIFGainMapOptions()
  ) -> AutoGainMapPolicy {
    let autoSubsample: Int
    let autoQuality: Double
    if quality >= 0.55 || minDimension < 1024 {
      let t = min(1.0, max(0.0, (quality - 0.55) / 0.45))
      autoSubsample = 1
      autoQuality = 0.40 + 0.38 * t
    } else {
      autoSubsample = 2
      autoQuality = min(0.50, max(0.25, 0.95 * quality))
    }
    return AutoGainMapPolicy(
      subsampleFactor: overrides.subsampleFactor ?? autoSubsample,
      gainMapQuality: overrides.quality ?? autoQuality)
  }
}

/// The pixel representation to encode into one HEIF container.
public enum HEIFRepresentation {
  case sdr(CIImage)
  case hdr(CIImage)
  case adaptiveHDR(sdrPrimary: CIImage, hdrAlternate: CIImage)
}

public struct HEIFEncodingRequest {
  public let representation: HEIFRepresentation
  public let outputBitDepth: HEIFBitDepth
  public let gainMapOptions: HEIFGainMapOptions
  public let sourceMetadata: CGImageMetadata?

  public init(
    representation: HEIFRepresentation,
    outputBitDepth: HEIFBitDepth,
    gainMapOptions: HEIFGainMapOptions = HEIFGainMapOptions(),
    sourceMetadata: CGImageMetadata? = nil
  ) {
    self.representation = representation
    self.outputBitDepth = outputBitDepth
    self.gainMapOptions = gainMapOptions
    self.sourceMetadata = sourceMetadata
  }
}

public enum HEIFEncodingError: Error, CustomStringConvertible {
  case imageDimensionsDoNotMatch(CGSize, CGSize)
  case invalidImageGeometry(CGSize)
  case invalidCompressionQuality(Double)
  case invalidGainMapSubsampleFactor(Int)
  case invalidGainMapOffset(Double)
  case primaryEncodingFailed
  case gainMapAuthoringFailed(String)
  case metadataCopyFailed(String)

  public var description: String {
    switch self {
    case .imageDimensionsDoNotMatch(let primarySize, let alternateSize):
      return "Primary and alternate image dimensions do not match: "
        + "\(primarySize.width)x\(primarySize.height) vs "
        + "\(alternateSize.width)x\(alternateSize.height)"
    case .invalidImageGeometry(let size):
      return "Image dimensions must be positive; received "
        + "\(size.width)x\(size.height)"
    case .invalidCompressionQuality(let quality):
      return "Compression quality must be between 0 and 1; received \(quality)"
    case .invalidGainMapSubsampleFactor(let factor):
      return "Gain map subsample factor must be 1, 2, or 4; received \(factor)"
    case .invalidGainMapOffset(let offset):
      return "Gain map offset must be positive and finite; received \(offset)"
    case .primaryEncodingFailed:
      return "Core Image failed to encode primary HEIF representation"
    case .gainMapAuthoringFailed(let reason):
      return "Could not author adaptive HDR gain map: \(reason)"
    case .metadataCopyFailed(let reason):
      return "Could not copy image metadata: \(reason)"
    }
  }
}
