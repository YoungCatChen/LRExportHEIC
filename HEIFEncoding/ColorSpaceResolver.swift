import CoreGraphics
import CoreImage
import Foundation
import simd

/// Infers canonical output and gain-map color spaces from input ICC profiles.
///
/// Lightroom's 16-bit HDR PQ TIFFs embed synthesized ICC profiles ("sRGB PQ",
/// "P3 PQ", "Rec. 2020 PQ") whose `CGColorSpace.name` is nil, and 32-bit float
/// TIFFs embed linear-TRC profiles that clip >1.0 HDR values and band shadows
/// if passed directly to integer HEIF encoders. Rather than parsing raw ICC
/// tags, we render five probe pixels into `extendedLinearITUR_2020` (<0.02 ms)
/// to classify primaries and transfer linearity directly through ColorSync.
enum ColorSpaceResolver {
  enum CanonicalGamut: String, CaseIterable {
    case sRGB
    case displayP3
    case adobeRGB
    case rec2020
    case rommRGB

    var sdrColorSpace: CGColorSpace {
      switch self {
      case .sRGB:
        return CGColorSpace(name: CGColorSpace.sRGB)!
      case .displayP3:
        return CGColorSpace(name: CGColorSpace.displayP3)!
      case .adobeRGB:
        return CGColorSpace(name: CGColorSpace.adobeRGB1998)!
      case .rec2020:
        return CGColorSpace(name: CGColorSpace.itur_2020)!
      case .rommRGB:
        return CGColorSpace(name: CGColorSpace.rommrgb)!
      }
    }

    var pqColorSpace: CGColorSpace {
      switch self {
      case .sRGB:
        return CGColorSpace(name: CGColorSpace.itur_709_PQ)!
      case .displayP3:
        return CGColorSpace(name: CGColorSpace.displayP3_PQ)!
      case .adobeRGB, .rec2020, .rommRGB:
        return CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
      }
    }

    var extendedLinearColorSpace: CGColorSpace {
      switch self {
      case .sRGB:
        return CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
      case .displayP3:
        return CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
      case .adobeRGB, .rec2020, .rommRGB:
        return CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
      }
    }

    /// Matches the NCLX `colr` tuples Apple emits on native `tmap` items
    /// (notably Display P3 PQ uses matrix 6 / BT.601 rather than 1).
    var pqNCLX: (primaries: UInt16, transfer: UInt16, matrix: UInt16) {
      switch self {
      case .sRGB:
        return (1, 16, 1)
      case .displayP3:
        return (12, 16, 6)
      case .adobeRGB, .rec2020, .rommRGB:
        return (9, 16, 9)
      }
    }
  }

  struct AdaptiveHDRColorPlan {
    let primaryColorSpace: CGColorSpace
    let workingLinearSpace: CGColorSpace
    let useBaseColorSpace: Bool
    let alternateNCLX: (primaries: UInt16, transfer: UInt16, matrix: UInt16)
  }

  private struct Classification {
    let matchedGamut: CanonicalGamut?
    let nearestGamut: CanonicalGamut
    let isLinearTRC: Bool
  }

  private static let probeSpace2020 = CGColorSpace(
    name: CGColorSpace.extendedLinearITUR_2020)!
  private static let probeContext = CIContext(options: [
    .workingColorSpace: probeSpace2020,
    .workingFormat: CIFormat.RGBAf,
    .cacheIntermediates: false,
  ])
  private static let referencePrimaries:
    [(
      gamut: CanonicalGamut,
      r: SIMD3<Double>,
      g: SIMD3<Double>,
      b: SIMD3<Double>
    )] = CanonicalGamut.allCases.map { gamut in
      let sig = measureSignature(gamut.sdrColorSpace)
      return (gamut, sig.r, sig.g, sig.b)
    }

  static func resolveOutputColorSpace(
    for representation: HEIFRepresentation
  ) -> CGColorSpace {
    switch representation {
    case .sdr(let sdr):
      return resolveSDRPrimaryColorSpace(sdr.colorSpace).colorSpace
    case .hdr(let hdr):
      return classify(hdr.colorSpace).nearestGamut.pqColorSpace
    case .adaptiveHDR(let sdr, let hdr):
      return resolveAdaptiveHDRPlan(
        sdrColorSpace: sdr.colorSpace,
        hdrColorSpace: hdr.colorSpace
      ).primaryColorSpace
    }
  }

  static func resolveAdaptiveHDRPlan(
    sdrColorSpace: CGColorSpace?,
    hdrColorSpace: CGColorSpace?
  ) -> AdaptiveHDRColorPlan {
    let sdrResolved = resolveSDRPrimaryColorSpace(sdrColorSpace)
    let hdrGamut = classify(hdrColorSpace).nearestGamut

    if let sdrGamut = sdrResolved.canonicalGamut,
      sdrGamut == hdrGamut,
      sdrGamut == .sRGB || sdrGamut == .displayP3 || sdrGamut == .rec2020
    {
      return AdaptiveHDRColorPlan(
        primaryColorSpace: sdrResolved.colorSpace,
        workingLinearSpace: sdrGamut.extendedLinearColorSpace,
        useBaseColorSpace: true,
        alternateNCLX: sdrGamut.pqNCLX)
    }

    // Undocumented Core Image quirk: whenever `tmap` sets
    // `use_base_colour_space = false` (`BaseColorIsWorkingColor == False`),
    // Core Image's `applyingGainMap` / `.expandToHDR` ignores `tmap`'s `colr`
    // primaries and evaluates the gain map in `extendedLinearITUR_2020`.
    // Computing non-matching gamuts in linear BT.2020 and tagging `tmap` as
    // BT.2100 PQ (9, 16, 9) keeps Core Image and standard ISO 21496-1 decoders
    // in exact agreement while enclosing sRGB, P3, and Adobe RGB without
    // negative primaries.
    return AdaptiveHDRColorPlan(
      primaryColorSpace: sdrResolved.colorSpace,
      workingLinearSpace: CanonicalGamut.rec2020.extendedLinearColorSpace,
      useBaseColorSpace: false,
      alternateNCLX: CanonicalGamut.rec2020.pqNCLX)
  }

  private static func resolveSDRPrimaryColorSpace(
    _ inputColorSpace: CGColorSpace?
  ) -> (colorSpace: CGColorSpace, canonicalGamut: CanonicalGamut?) {
    guard let inputColorSpace, inputColorSpace.model == .rgb else {
      return (CanonicalGamut.sRGB.sdrColorSpace, .sRGB)
    }
    let info = classify(inputColorSpace)
    if let matched = info.matchedGamut {
      return (matched.sdrColorSpace, matched)
    }
    if info.isLinearTRC || CGColorSpaceUsesITUR_2100TF(inputColorSpace) {
      return (info.nearestGamut.sdrColorSpace, info.nearestGamut)
    }
    // Preserve custom non-linear camera/printer ICC profiles verbatim.
    return (inputColorSpace, nil)
  }

  private static func classify(_ colorSpace: CGColorSpace?) -> Classification {
    guard let colorSpace, colorSpace.model == .rgb else {
      return Classification(
        matchedGamut: .sRGB,
        nearestGamut: .sRGB,
        isLinearTRC: false)
    }
    let sig = measureSignature(colorSpace)
    let isHDR = CGColorSpaceUsesITUR_2100TF(colorSpace) || sig.peak > 1.05
    let isLinear = !isHDR && abs(sig.mid - 0.5) < 0.03

    var bestGamut: CanonicalGamut = .sRGB
    var bestError = Double.greatestFiniteMagnitude
    for ref in referencePrimaries {
      let error =
        simd_length(sig.r - ref.r)
        + simd_length(sig.g - ref.g)
        + simd_length(sig.b - ref.b)
      if error < bestError {
        bestError = error
        bestGamut = ref.gamut
      }
    }
    return Classification(
      matchedGamut: bestError < 0.01 ? bestGamut : nil,
      nearestGamut: bestGamut,
      isLinearTRC: isLinear)
  }

  private static func measureSignature(
    _ colorSpace: CGColorSpace
  ) -> (
    r: SIMD3<Double>,
    g: SIMD3<Double>,
    b: SIMD3<Double>,
    mid: Double,
    peak: Double
  ) {
    let sourcePixels: [Float] = [
      1, 0, 0, 1,
      0, 1, 0, 1,
      0, 0, 1, 1,
      0.5, 0.5, 0.5, 1,
      1, 1, 1, 1,
    ]
    let probeImage = CIImage(
      bitmapData: Data(bytes: sourcePixels, count: 80),
      bytesPerRow: 80,
      size: CGSize(width: 5, height: 1),
      format: .RGBAf,
      colorSpace: colorSpace)
    var rendered = [Float](repeating: 0, count: 20)
    probeContext.render(
      probeImage,
      toBitmap: &rendered,
      rowBytes: 80,
      bounds: CGRect(x: 0, y: 0, width: 5, height: 1),
      format: .RGBAf,
      colorSpace: probeSpace2020)

    // Normalize each primary by its own channel sum rather than white peak so
    // non-separable scene OOTFs (such as HLG's Y^0.2 luminance term) cancel out.
    func barycentric(_ offset: Int) -> SIMD3<Double> {
      let v = SIMD3<Double>(
        Double(rendered[offset]),
        Double(rendered[offset + 1]),
        Double(rendered[offset + 2]))
      let sum = v.x + v.y + v.z
      return sum > 1e-9 ? v / sum : .zero
    }

    let peak = Double(max(rendered[17], 1e-6))
    let mid = Double(rendered[13]) / peak
    return (barycentric(0), barycentric(4), barycentric(8), mid, peak)
  }
}
