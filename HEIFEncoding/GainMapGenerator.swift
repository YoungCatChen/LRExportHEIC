import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Metal
import simd

struct ChannelGainParams {
  let gainMin: Double
  let gainMax: Double
  let gamma: Double
  let baseOffset: Double
  let alternateOffset: Double
}

/// Serializes the 142-byte (3-channel) or 62-byte (1-channel) ISO 21496-1
/// `ToneMapImage` payload stored inside the HEIF `idat` box.
struct ISO21496Params {
  let isMultichannel: Bool
  let useBaseColorSpace: Bool
  let baseHeadroomStops: Double
  let alternateHeadroomStops: Double
  let channels: [ChannelGainParams]

  func serializeToneMapPayload() -> Data {
    var out = Data()
    out.append(0)
    appendUInt16(&out, 0)
    appendUInt16(&out, 0)
    var flags: UInt8 = 0
    if isMultichannel { flags |= 0x80 }
    if useBaseColorSpace { flags |= 0x40 }
    out.append(flags)

    let (baseNum, baseDen) = unsignedFraction(baseHeadroomStops)
    let (altNum, altDen) = unsignedFraction(alternateHeadroomStops)
    appendUInt32(&out, baseNum)
    appendUInt32(&out, baseDen)
    appendUInt32(&out, altNum)
    appendUInt32(&out, altDen)

    let count = isMultichannel ? 3 : 1
    for i in 0..<count {
      let ch = channels[min(i, channels.count - 1)]
      let (minN, minD) = signedFraction(ch.gainMin)
      let (maxN, maxD) = signedFraction(ch.gainMax)
      let (gamN, gamD) = unsignedFraction(ch.gamma)
      let (boffN, boffD) = signedFraction(ch.baseOffset)
      let (aoffN, aoffD) = signedFraction(ch.alternateOffset)
      appendInt32(&out, minN)
      appendUInt32(&out, minD)
      appendInt32(&out, maxN)
      appendUInt32(&out, maxD)
      appendUInt32(&out, gamN)
      appendUInt32(&out, gamD)
      appendInt32(&out, boffN)
      appendUInt32(&out, boffD)
      appendInt32(&out, aoffN)
      appendUInt32(&out, aoffD)
    }
    return out
  }
}

struct PreparedGainMap {
  let width: Int
  let height: Int
  let pixelBuffer: CVPixelBuffer
  let params: ISO21496Params
  let toneMapPayload: Data
}

/// Computes normalized RGB gain-map rasters and hardware-encodes them to HEIC
/// in memory.
///
/// Pixel preparation (`prepare`) is separated from HEVC compression (`encode`)
/// so `--size-limit` binary search can compute the gain-map buffer once per
/// subsample factor and re-encode it at candidate qualities in tens of ms.
enum GainMapGenerator {
  private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

  static func prepare(
    sdr: CIImage,
    hdr: CIImage,
    workingLinearSpace: CGColorSpace,
    useBaseColorSpace: Bool,
    subsampleFactor: Int,
    baseOffset: Double,
    alternateOffset: Double
  ) throws -> PreparedGainMap {
    let fullW = Int(sdr.extent.width.rounded())
    let fullH = Int(sdr.extent.height.rounded())
    guard fullW >= 1, fullH >= 1 else {
      throw HEIFEncodingError.invalidImageGeometry(sdr.extent.size)
    }
    let gmW = max(1, fullW / subsampleFactor)
    let gmH = max(1, fullH / subsampleFactor)

    if let metal = MetalGainMapPipeline.shared {
      return try metal.prepare(
        sdr: sdr,
        hdr: hdr,
        gmW: gmW,
        gmH: gmH,
        subsampleFactor: subsampleFactor,
        workingLinearSpace: workingLinearSpace,
        useBaseColorSpace: useBaseColorSpace,
        baseOffset: baseOffset,
        alternateOffset: alternateOffset)
    }

    return try prepareCPUStripFallback(
      sdr: sdr,
      hdr: hdr,
      gmW: gmW,
      gmH: gmH,
      subsampleFactor: subsampleFactor,
      workingLinearSpace: workingLinearSpace,
      useBaseColorSpace: useBaseColorSpace,
      baseOffset: baseOffset,
      alternateOffset: alternateOffset)
  }

  static func encode(
    _ prepared: PreparedGainMap,
    quality: Double,
    context: CIContext
  ) throws -> Data {
    // Tagging both input and output with the same `sRGB` space makes Core Image
    // treat the color transform as an identity pass-through into VideoToolbox,
    // preserving our normalized [0, 255] gain values untouched. `ISOBMFFGainMapMuxer`
    // later replaces the container `colr` box with Unspecified `nclx(2, 2, 6)`.
    let taggedImage = CIImage(
      cvPixelBuffer: prepared.pixelBuffer,
      options: [.colorSpace: sRGB])
    let options: [CIImageRepresentationOption: Any] = [
      kCGImageDestinationLossyCompressionQuality
        as CIImageRepresentationOption: quality
    ]
    guard
      let data = context.heifRepresentation(
        of: taggedImage,
        format: .RGBA8,
        colorSpace: sRGB,
        options: options)
    else {
      throw HEIFEncodingError.gainMapAuthoringFailed(
        "Core Image failed to encode gain map HEIF")
    }
    return data
  }

  fileprivate static func alignAndScale(
    _ image: CIImage,
    toWidth width: Int,
    height: Int,
    subsampleFactor: Int
  ) -> CIImage {
    let aligned = image.unpremultiplyingAlpha().transformed(
      by: CGAffineTransform(
        translationX: -image.extent.origin.x,
        y: -image.extent.origin.y))
    if subsampleFactor == 1 {
      return aligned
    }
    let sx = CGFloat(width) / aligned.extent.width
    let sy = CGFloat(height) / aligned.extent.height
    return
      aligned
      .clampedToExtent()
      .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
      .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
  }

  fileprivate static func makeBGRAPixelBuffer(
    width: Int,
    height: Int,
    metalCompatible: Bool
  ) throws -> CVPixelBuffer {
    var attrs: [CFString: Any] = [
      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
    ]
    if metalCompatible {
      attrs[kCVPixelBufferMetalCompatibilityKey] = true
    }
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault,
      width,
      height,
      kCVPixelFormatType_32BGRA,
      attrs as CFDictionary,
      &pixelBuffer)
    guard status == kCVReturnSuccess, let pixelBuffer else {
      throw HEIFEncodingError.gainMapAuthoringFailed(
        "CVPixelBufferCreate failed (\(status))")
    }
    return pixelBuffer
  }

  fileprivate static func buildParams(
    gMin: SIMD3<Float>,
    gMax: SIMD3<Float>,
    peakHDR: Float,
    useBaseColorSpace: Bool,
    baseOffset: Double,
    alternateOffset: Double
  ) -> ISO21496Params {
    let altStops = max(0.0001, log2(Double(max(1.0001, peakHDR))))
    let channels = (0..<3).map { c in
      ChannelGainParams(
        gainMin: Double(gMin[c]),
        gainMax: Double(gMax[c]),
        gamma: 1.0,
        baseOffset: baseOffset,
        alternateOffset: alternateOffset)
    }
    return ISO21496Params(
      isMultichannel: true,
      useBaseColorSpace: useBaseColorSpace,
      baseHeadroomStops: 0.0,
      alternateHeadroomStops: altStops,
      channels: channels)
  }

  private static func prepareCPUStripFallback(
    sdr: CIImage,
    hdr: CIImage,
    gmW: Int,
    gmH: Int,
    subsampleFactor: Int,
    workingLinearSpace: CGColorSpace,
    useBaseColorSpace: Bool,
    baseOffset: Double,
    alternateOffset: Double
  ) throws -> PreparedGainMap {
    let workContext = CIContext(options: [
      .workingColorSpace: workingLinearSpace,
      .workingFormat: CIFormat.RGBAf,
      .cacheIntermediates: false,
    ])
    let sdrScaled = alignAndScale(
      sdr,
      toWidth: gmW,
      height: gmH,
      subsampleFactor: subsampleFactor)
    let hdrScaled = alignAndScale(
      hdr,
      toWidth: gmW,
      height: gmH,
      subsampleFactor: subsampleFactor)

    let stripH = 512
    let stripRowBytes = gmW * 16
    var sdrStrip = [Float](repeating: 0, count: gmW * min(stripH, gmH) * 4)
    var hdrStrip = [Float](repeating: 0, count: gmW * min(stripH, gmH) * 4)
    var gains = [Float](repeating: 0, count: gmW * gmH * 3)

    var gMin = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
    var gMax = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
    var peakHDR = max(Float(1.0), hdr.contentHeadroom)
    let bOff = Float(baseOffset)
    let aOff = Float(alternateOffset)

    for yStart in stride(from: 0, to: gmH, by: stripH) {
      let curH = min(stripH, gmH - yStart)
      let rect = CGRect(
        x: 0,
        y: gmH - (yStart + curH),
        width: gmW,
        height: curH)
      sdrStrip.withUnsafeMutableBytes { ptr in
        workContext.render(
          sdrScaled,
          toBitmap: ptr.baseAddress!,
          rowBytes: stripRowBytes,
          bounds: rect,
          format: .RGBAf,
          colorSpace: workingLinearSpace)
      }
      hdrStrip.withUnsafeMutableBytes { ptr in
        workContext.render(
          hdrScaled,
          toBitmap: ptr.baseAddress!,
          rowBytes: stripRowBytes,
          bounds: rect,
          format: .RGBAf,
          colorSpace: workingLinearSpace)
      }

      let pxCount = gmW * curH
      let dstBase = yStart * gmW * 3
      for i in 0..<pxCount {
        let si = i * 4
        let s = simd_max(
          SIMD3<Float>(sdrStrip[si], sdrStrip[si + 1], sdrStrip[si + 2]),
          .zero)
        let h = simd_max(
          SIMD3<Float>(hdrStrip[si], hdrStrip[si + 1], hdrStrip[si + 2]),
          .zero)
        peakHDR = max(peakHDR, max(h.x, max(h.y, h.z)))
        let g = SIMD3<Float>(
          log2(max(h.x + aOff, 1e-6) / max(s.x + bOff, 1e-6)),
          log2(max(h.y + aOff, 1e-6) / max(s.y + bOff, 1e-6)),
          log2(max(h.z + aOff, 1e-6) / max(s.z + bOff, 1e-6)))
        gMin = simd_min(gMin, g)
        gMax = simd_max(gMax, g)
        let di = dstBase + i * 3
        gains[di] = g.x
        gains[di + 1] = g.y
        gains[di + 2] = g.z
      }
    }

    for c in 0..<3 where gMax[c] - gMin[c] < 1e-5 {
      gMax[c] = gMin[c] + 1e-5
    }
    let invSpan = SIMD3<Float>(
      1.0 / (gMax[0] - gMin[0]),
      1.0 / (gMax[1] - gMin[1]),
      1.0 / (gMax[2] - gMin[2]))

    let pb = try makeBGRAPixelBuffer(
      width: gmW,
      height: gmH,
      metalCompatible: false)
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let dstBase = CVPixelBufferGetBaseAddress(pb)!
      .assumingMemoryBound(to: UInt8.self)
    let dstStride = CVPixelBufferGetBytesPerRow(pb)

    for y in 0..<gmH {
      let rowPtr = dstBase.advanced(by: y * dstStride)
      let srcRow = y * gmW * 3
      for x in 0..<gmW {
        let si = srcRow + x * 3
        let g = SIMD3<Float>(gains[si], gains[si + 1], gains[si + 2])
        let u = simd_clamp((g - gMin) * invSpan, .zero, .one) * 255.0
        let di = x * 4
        rowPtr[di] = UInt8(u.z.rounded())
        rowPtr[di + 1] = UInt8(u.y.rounded())
        rowPtr[di + 2] = UInt8(u.x.rounded())
        rowPtr[di + 3] = 255
      }
    }

    let params = buildParams(
      gMin: gMin,
      gMax: gMax,
      peakHDR: peakHDR,
      useBaseColorSpace: useBaseColorSpace,
      baseOffset: baseOffset,
      alternateOffset: alternateOffset)
    return PreparedGainMap(
      width: gmW,
      height: gmH,
      pixelBuffer: pb,
      params: params,
      toneMapPayload: params.serializeToneMapPayload())
  }
}

/// Strip-streamed Metal compute pipeline for gain-map authoring.
///
/// We use runtime `MTLDevice.makeLibrary(source:)` + 512-row `CIRenderDestination`
/// strips instead of `CIColorKernel` + `CIAreaMinimum/Maximum`: Xcode 26 split
/// offline `metal -fcikernel` into an optional toolchain download, runtime
/// `CIColorKernel(source:)` is deprecated, and evaluating four full-frame nodes
/// over two 16-bit 33 MP TIFFs ballooned peak RSS to ~2.8 GB. Streaming 512-row
/// strips keeps only ~14 MB of strip textures alive and finishes in ~200–370 ms.
private final class MetalGainMapPipeline {
  static let shared: MetalGainMapPipeline? = try? MetalGainMapPipeline()

  private let device: MTLDevice
  private let queue: MTLCommandQueue
  private let pass1Pipeline: MTLComputePipelineState
  private let reducePipeline: MTLComputePipelineState
  private let pass2Pipeline: MTLComputePipelineState

  private struct Pass1Params {
    var baseOff: Float
    var altOff: Float
    var yOffset: UInt32
    var width: UInt32
    var curH: UInt32
  }

  private struct Pass2Params {
    var gMinX: Float
    var gMinY: Float
    var gMinZ: Float
    var pad0: Float
    var invSpanX: Float
    var invSpanY: Float
    var invSpanZ: Float
    var pad1: Float
  }

  private init() throws {
    guard
      let dev = MTLCreateSystemDefaultDevice(),
      let cmdQueue = dev.makeCommandQueue()
    else {
      throw HEIFEncodingError.gainMapAuthoringFailed("Metal device unavailable")
    }
    self.device = dev
    self.queue = cmdQueue

    let shaderSource = """
      #include <metal_stdlib>
      using namespace metal;

      struct Pass1Params {
        float baseOff;
        float altOff;
        uint yOffset;
        uint width;
        uint curH;
      };

      kernel void logGainStrip(
        texture2d<half, access::read> sdrStrip [[texture(0)]],
        texture2d<half, access::read> hdrStrip [[texture(1)]],
        texture2d<half, access::write> gainFull [[texture(2)]],
        constant Pass1Params& p [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
      ) {
        if (gid.x >= p.width || gid.y >= p.curH) return;
        float3 s = max(float3(sdrStrip.read(gid).rgb), float3(0.0f));
        float3 hr = max(float3(hdrStrip.read(gid).rgb), float3(0.0f));
        float3 g = log2(
          max(hr + p.altOff, float3(1e-6f)) /
          max(s + p.baseOff, float3(1e-6f)));
        gainFull.write(half4(half3(g), 1.0h), uint2(gid.x, p.yOffset + gid.y));
      }

      kernel void reduceGainRows(
        texture2d<half, access::read> hdrStrip [[texture(0)]],
        texture2d<half, access::read> gainFull [[texture(1)]],
        device float* rowStats [[buffer(0)]],
        constant Pass1Params& p [[buffer(1)]],
        uint row [[thread_position_in_grid]]
      ) {
        if (row >= p.curH) return;
        float3 mn = float3(1e9f);
        float3 mx = float3(-1e9f);
        float pk = 1.0f;
        uint gy = p.yOffset + row;
        for (uint x = 0; x < p.width; ++x) {
          float3 hr = float3(hdrStrip.read(uint2(x, row)).rgb);
          pk = max(pk, max(hr.x, max(hr.y, hr.z)));
          float3 g = float3(gainFull.read(uint2(x, gy)).rgb);
          mn = min(mn, g);
          mx = max(mx, g);
        }
        uint base = gy * 8;
        rowStats[base + 0] = mn.x;
        rowStats[base + 1] = mn.y;
        rowStats[base + 2] = mn.z;
        rowStats[base + 3] = mx.x;
        rowStats[base + 4] = mx.y;
        rowStats[base + 5] = mx.z;
        rowStats[base + 6] = pk;
        rowStats[base + 7] = 0.0f;
      }

      struct Pass2Params {
        packed_float3 gMin;
        float pad0;
        packed_float3 invSpan;
        float pad1;
      };

      kernel void quantizeGainToBGRA(
        texture2d<half, access::read> gainFull [[texture(0)]],
        texture2d<half, access::write> outBGRA [[texture(1)]],
        constant Pass2Params& p [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
      ) {
        if (gid.x >= outBGRA.get_width() || gid.y >= outBGRA.get_height()) {
          return;
        }
        float3 g = float3(gainFull.read(gid).rgb);
        float3 u = clamp(
          (g - float3(p.gMin)) * float3(p.invSpan),
          0.0f,
          1.0f);
        outBGRA.write(half4(half3(u), 1.0h), gid);
      }
      """
    let library = try dev.makeLibrary(source: shaderSource, options: nil)
    guard
      let fn1 = library.makeFunction(name: "logGainStrip"),
      let fnR = library.makeFunction(name: "reduceGainRows"),
      let fn2 = library.makeFunction(name: "quantizeGainToBGRA")
    else {
      throw HEIFEncodingError.gainMapAuthoringFailed(
        "Metal kernel lookup failed")
    }
    self.pass1Pipeline = try dev.makeComputePipelineState(function: fn1)
    self.reducePipeline = try dev.makeComputePipelineState(function: fnR)
    self.pass2Pipeline = try dev.makeComputePipelineState(function: fn2)
  }

  func prepare(
    sdr: CIImage,
    hdr: CIImage,
    gmW: Int,
    gmH: Int,
    subsampleFactor: Int,
    workingLinearSpace: CGColorSpace,
    useBaseColorSpace: Bool,
    baseOffset: Double,
    alternateOffset: Double
  ) throws -> PreparedGainMap {
    let sScaled = GainMapGenerator.alignAndScale(
      sdr,
      toWidth: gmW,
      height: gmH,
      subsampleFactor: subsampleFactor)
    let hScaled = GainMapGenerator.alignAndScale(
      hdr,
      toWidth: gmW,
      height: gmH,
      subsampleFactor: subsampleFactor)

    func makeTexture(_ w: Int, _ h: Int) throws -> MTLTexture {
      let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float,
        width: w,
        height: h,
        mipmapped: false)
      desc.usage = [.shaderRead, .shaderWrite]
      desc.storageMode = .private
      guard let tex = device.makeTexture(descriptor: desc) else {
        throw HEIFEncodingError.gainMapAuthoringFailed(
          "Could not allocate \(w)x\(h) Metal texture")
      }
      return tex
    }

    let stripH = 512
    let sdrStripTex = try makeTexture(gmW, min(stripH, gmH))
    let hdrStripTex = try makeTexture(gmW, min(stripH, gmH))
    var gainFullTex: MTLTexture? = try makeTexture(gmW, gmH)
    guard
      let rowStatsBuf = device.makeBuffer(
        length: gmH * 8 * MemoryLayout<Float>.size,
        options: .storageModeShared)
    else {
      throw HEIFEncodingError.gainMapAuthoringFailed(
        "Could not allocate row stats buffer")
    }

    let workContext = CIContext(
      mtlDevice: device,
      options: [
        .workingColorSpace: workingLinearSpace,
        .workingFormat: CIFormat.RGBAh,
        .cacheIntermediates: false,
      ])

    // Core Image's origin is bottom-left (`y = 0` at the bottom), whereas Metal
    // textures and `CVPixelBuffer` start at the top row. For the final partial
    // strip (`curH < stripH`), allocate an exact-height texture: reusing the
    // 512-tall texture with `isFlipped = true` flips against the full 512 height
    // and lands the rendered rows at the bottom, leaving `0..<curH` uninitialized.
    for yStart in stride(from: 0, to: gmH, by: stripH) {
      let curH = min(stripH, gmH - yStart)
      let rect = CGRect(
        x: 0,
        y: gmH - (yStart + curH),
        width: gmW,
        height: curH)

      let curSdrTex =
        (curH == sdrStripTex.height)
        ? sdrStripTex : try makeTexture(gmW, curH)
      let curHdrTex =
        (curH == hdrStripTex.height)
        ? hdrStripTex : try makeTexture(gmW, curH)

      let sDest = CIRenderDestination(
        mtlTexture: curSdrTex,
        commandBuffer: nil)
      sDest.colorSpace = workingLinearSpace
      sDest.isFlipped = true
      let sTask = try workContext.startTask(
        toRender: sScaled,
        from: rect,
        to: sDest,
        at: .zero)

      let hDest = CIRenderDestination(
        mtlTexture: curHdrTex,
        commandBuffer: nil)
      hDest.colorSpace = workingLinearSpace
      hDest.isFlipped = true
      let hTask = try workContext.startTask(
        toRender: hScaled,
        from: rect,
        to: hDest,
        at: .zero)

      _ = try sTask.waitUntilCompleted()
      _ = try hTask.waitUntilCompleted()

      guard
        let cmd = queue.makeCommandBuffer(),
        let enc = cmd.makeComputeCommandEncoder()
      else {
        throw HEIFEncodingError.gainMapAuthoringFailed(
          "Could not create Metal command encoder")
      }

      var p1 = Pass1Params(
        baseOff: Float(baseOffset),
        altOff: Float(alternateOffset),
        yOffset: UInt32(yStart),
        width: UInt32(gmW),
        curH: UInt32(curH))

      enc.setComputePipelineState(pass1Pipeline)
      enc.setTexture(curSdrTex, index: 0)
      enc.setTexture(curHdrTex, index: 1)
      enc.setTexture(gainFullTex, index: 2)
      enc.setBytes(&p1, length: MemoryLayout<Pass1Params>.stride, index: 0)
      let w1 = pass1Pipeline.threadExecutionWidth
      let h1 = max(1, pass1Pipeline.maxTotalThreadsPerThreadgroup / w1)
      enc.dispatchThreads(
        MTLSize(width: gmW, height: curH, depth: 1),
        threadsPerThreadgroup: MTLSize(width: w1, height: h1, depth: 1))

      enc.setComputePipelineState(reducePipeline)
      enc.setTexture(curHdrTex, index: 0)
      enc.setTexture(gainFullTex, index: 1)
      enc.setBuffer(rowStatsBuf, offset: 0, index: 0)
      enc.setBytes(&p1, length: MemoryLayout<Pass1Params>.stride, index: 1)
      let rGroup = min(curH, reducePipeline.maxTotalThreadsPerThreadgroup)
      enc.dispatchThreads(
        MTLSize(width: curH, height: 1, depth: 1),
        threadsPerThreadgroup: MTLSize(width: rGroup, height: 1, depth: 1))
      enc.endEncoding()

      cmd.commit()
      cmd.waitUntilCompleted()
      if let err = cmd.error {
        throw HEIFEncodingError.gainMapAuthoringFailed(err.localizedDescription)
      }
    }

    let statsPtr = rowStatsBuf.contents().assumingMemoryBound(to: Float.self)
    var gMin = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
    var gMax = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
    var peakHDR = max(Float(1.0), hdr.contentHeadroom)
    for row in 0..<gmH {
      let base = row * 8
      gMin = simd_min(
        gMin,
        SIMD3<Float>(statsPtr[base], statsPtr[base + 1], statsPtr[base + 2]))
      gMax = simd_max(
        gMax,
        SIMD3<Float>(
          statsPtr[base + 3],
          statsPtr[base + 4],
          statsPtr[base + 5]))
      peakHDR = max(peakHDR, statsPtr[base + 6])
    }
    for c in 0..<3 where gMax[c] - gMin[c] < 1e-5 {
      gMax[c] = gMin[c] + 1e-5
    }
    let invSpan = SIMD3<Float>(
      1.0 / (gMax[0] - gMin[0]),
      1.0 / (gMax[1] - gMin[1]),
      1.0 / (gMax[2] - gMin[2]))

    // Quantize directly into an IOSurface-backed BGRA8 CVPixelBuffer for
    // zero-copy VideoToolbox encoding, then drop the float16 gain texture
    // immediately (~250 MB at 33 MP 1:1) before starting HEVC compression.
    let pixelBuffer = try GainMapGenerator.makeBGRAPixelBuffer(
      width: gmW,
      height: gmH,
      metalCompatible: true)
    var texCache: CVMetalTextureCache?
    var cvMetalTex: CVMetalTexture?
    guard
      CVMetalTextureCacheCreate(
        kCFAllocatorDefault,
        nil,
        device,
        nil,
        &texCache) == kCVReturnSuccess,
      let texCache,
      CVMetalTextureCacheCreateTextureFromImage(
        kCFAllocatorDefault,
        texCache,
        pixelBuffer,
        nil,
        .bgra8Unorm,
        gmW,
        gmH,
        0,
        &cvMetalTex) == kCVReturnSuccess,
      let cvMetalTex,
      let outTexture = CVMetalTextureGetTexture(cvMetalTex)
    else {
      throw HEIFEncodingError.gainMapAuthoringFailed(
        "Could not bind BGRA8 CVPixelBuffer to Metal texture")
    }

    guard
      let cmd2 = queue.makeCommandBuffer(),
      let enc2 = cmd2.makeComputeCommandEncoder()
    else {
      throw HEIFEncodingError.gainMapAuthoringFailed(
        "Could not create Pass 2 Metal command encoder")
    }
    var p2 = Pass2Params(
      gMinX: gMin[0],
      gMinY: gMin[1],
      gMinZ: gMin[2],
      pad0: 0,
      invSpanX: invSpan[0],
      invSpanY: invSpan[1],
      invSpanZ: invSpan[2],
      pad1: 0)
    enc2.setComputePipelineState(pass2Pipeline)
    enc2.setTexture(gainFullTex, index: 0)
    enc2.setTexture(outTexture, index: 1)
    enc2.setBytes(&p2, length: MemoryLayout<Pass2Params>.stride, index: 0)
    let w2 = pass2Pipeline.threadExecutionWidth
    let h2 = max(1, pass2Pipeline.maxTotalThreadsPerThreadgroup / w2)
    enc2.dispatchThreads(
      MTLSize(width: gmW, height: gmH, depth: 1),
      threadsPerThreadgroup: MTLSize(width: w2, height: h2, depth: 1))
    enc2.endEncoding()
    cmd2.commit()
    cmd2.waitUntilCompleted()
    gainFullTex = nil
    if let err = cmd2.error {
      throw HEIFEncodingError.gainMapAuthoringFailed(err.localizedDescription)
    }

    let params = GainMapGenerator.buildParams(
      gMin: gMin,
      gMax: gMax,
      peakHDR: peakHDR,
      useBaseColorSpace: useBaseColorSpace,
      baseOffset: baseOffset,
      alternateOffset: alternateOffset)
    return PreparedGainMap(
      width: gmW,
      height: gmH,
      pixelBuffer: pixelBuffer,
      params: params,
      toneMapPayload: params.serializeToneMapPayload())
  }
}

private func unsignedFraction(_ value: Double) -> (UInt32, UInt32) {
  if value <= 0 { return (0, 1) }
  if value == 1.0 { return (1, 1) }
  let den: UInt32 = 1_048_576
  let scaled = min(Double(UInt32.max), (value * Double(den)).rounded())
  return (UInt32(scaled), den)
}

private func signedFraction(_ value: Double) -> (Int32, UInt32) {
  if value == 0 { return (0, 1) }
  let den: UInt32 = 1_048_576
  let scaled = max(
    Double(Int32.min),
    min(Double(Int32.max), (value * Double(den)).rounded()))
  return (Int32(scaled), den)
}

private func appendUInt16(_ data: inout Data, _ value: UInt16) {
  var be = value.bigEndian
  withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

private func appendUInt32(_ data: inout Data, _ value: UInt32) {
  var be = value.bigEndian
  withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

private func appendInt32(_ data: inout Data, _ value: Int32) {
  var be = value.bigEndian
  withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}
