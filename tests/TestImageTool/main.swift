import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

private enum ToolError: Error, CustomStringConvertible {
  case failed(String)
  var description: String {
    switch self {
    case .failed(let m): return m
    }
  }
}

private struct FixtureManifest: Codable { let files: [String: String] }

private struct ImageInspection: Codable {
  var path: String
  var exists = false
  var fileSize = 0
  var sha256: String?
  var uti: String?
  var width: Int?
  var height: Int?
  var bitDepth: Int?
  var profileName: String?
  var hasISOGainMap = false
  var gainMapFourCC: String?
  var gainMapChannels: Int?
  var gainMapWidth: Int?
  var gainMapHeight: Int?
  var baseHeadroom: Double?
  var hdrHeadroom: Double?
  var cameraMake: String?
  var cameraModel: String?
  var focalLength: Double?
  var fNumber: Double?
  var iso: Int?
  var hasGPS = false
  var gpsLatitude: Double?
  var gpsLongitude: Double?
  var title: String?
  var description: String?
  var copyright: String?
  var keywords: [String] = []
  var dcFormat: String?
}

private struct WatermarkDiff: Codable {
  let width: Int
  let height: Int
  let sdrTopRMSE: Double
  let sdrBottomRMSE: Double
  let hdrTopRMSE: Double
  let hdrBottomRMSE: Double
}

private let ctx = CIContext()
private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
private let linSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
private let pq2100 = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
private let usage =
  "Usage: heic-test-tool <generate-fixtures <outDir> | inspect <file...> | diff-watermark <control.heic> <watermarked.heic>>"

private func sha256Hex(_ url: URL) throws -> String {
  SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}

private func printJSON<T: Encodable>(_ v: T) throws {
  let enc = JSONEncoder()
  enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  print(String(decoding: try enc.encode(v), as: UTF8.self))
}

private func patch(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ rect: CGRect, cs: CGColorSpace = linSRGB) -> CIImage {
  CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1.0, colorSpace: cs)!).cropped(to: rect)
}

private func writeFixture(
  _ image: CIImage, to url: URL, uti: UTType, cs: CGColorSpace, format: CIFormat = .RGBA16,
  xmpTags: [(String, Any)] = [], props: [CFString: Any] = [:]
) throws {
  guard
    let cg = ctx.createCGImage(image, from: image.extent, format: format, colorSpace: cs),
    let dst = CGImageDestinationCreateWithURL(url as CFURL, uti.identifier as CFString, 1, nil)
  else { throw ToolError.failed("Cannot create destination \(url.path)") }
  let meta = CGImageMetadataCreateMutable()
  for (k, v) in xmpTags { _ = CGImageMetadataSetValueWithPath(meta, nil, k as CFString, v as CFTypeRef) }
  CGImageDestinationAddImageAndMetadata(dst, cg, xmpTags.isEmpty ? nil : meta, props as CFDictionary)
  guard CGImageDestinationFinalize(dst) else { throw ToolError.failed("Finalize failed: \(url.path)") }
}

private func generateFixtures(in rootPath: String) throws {
  let root = URL(fileURLWithPath: rootPath, isDirectory: true)
  let luaDir = root.appendingPathComponent("lua", isDirectory: true)
  let e2eDir = root.appendingPathComponent("e2e", isDirectory: true)
  for sub in ["lua", "e2e/day1", "e2e/day2"] {
    try FileManager.default.createDirectory(at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
  }

  let b64 = CGRect(x: 0, y: 0, width: 64, height: 48)
  let sdr = patch(0.7, 0.25, 0.2, CGRect(x: 32, y: 0, width: 32, height: 48))
    .composited(over: patch(0.15, 0.55, 0.75, b64)).cropped(to: b64)
  let hdr = patch(3.6, 2.8, 1.4, CGRect(x: 32, y: 16, width: 32, height: 32)).composited(over: sdr).cropped(to: b64)
  let luaTags: [(String, Any)] = [
    ("tiff:Make", "Canon"), ("tiff:Model", "Canon EOS R5"), ("dc:format", "image/tiff"),
  ]
  for (name, img, cs) in [
    ("sRGB.tif", sdr, CGColorSpace.sRGB), ("DisplayP3.tif", sdr, CGColorSpace.displayP3),
    ("AdobeRGB.tif", sdr, CGColorSpace.adobeRGB1998), ("Rec2020.tif", sdr, CGColorSpace.itur_2020),
    ("sRGB_hdr.tif", hdr, CGColorSpace.itur_709_PQ), ("p3_hdr.tif", hdr, CGColorSpace.displayP3_PQ),
    ("Rec2020_hdr.tif", hdr, CGColorSpace.itur_2100_PQ),
  ] {
    try writeFixture(
      img, to: luaDir.appendingPathComponent(name), uti: .tiff, cs: CGColorSpace(name: cs)!, xmpTags: luaTags)
  }
  try writeFixture(
    sdr, to: luaDir.appendingPathComponent("original_source.HEIC"), uti: .heic, cs: sRGB, format: .RGBA8,
    xmpTags: [("dc:format", "image/heic")])

  let target = patch(0.4, 3.2, 3.8, CGRect(x: 240, y: 216, width: 240, height: 144))
    .composited(over: patch(4.0, 2.5, 1.2, CGRect(x: 0, y: 216, width: 240, height: 144)))
    .composited(over: patch(0.65, 0.24, 0.18, CGRect(x: 0, y: 108, width: 480, height: 108)))
    .composited(over: patch(0.02, 0.03, 0.04, CGRect(x: 0, y: 0, width: 480, height: 108)))
    .cropped(to: CGRect(x: 0, y: 0, width: 480, height: 360))
  let (title, desc, rights, kws) = (
    "Golden Gate HDR Test", "Layer 2 automated HDR metadata caption", "Copyright 2026 LRExportHEIC Test",
    ["hdrtest", "layer2e2e"]
  )
  try writeFixture(
    target, to: e2eDir.appendingPathComponent("hdr_meta_source.tif"), uti: .tiff, cs: pq2100,
    xmpTags: [("dc:title", title), ("dc:description", desc), ("dc:rights", rights), ("dc:subject", kws as CFArray)],
    props: [
      kCGImagePropertyTIFFDictionary: [
        kCGImagePropertyTIFFMake: "TestCamCorp", kCGImagePropertyTIFFModel: "LRExportHEICCam Mark II",
        kCGImagePropertyTIFFCopyright: rights,
      ],
      kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifDateTimeOriginal: "2025:08:15 14:30:45", kCGImagePropertyExifFocalLength: 50.0,
        kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifISOSpeedRatings: [400],
      ],
      kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 37.7749, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 122.4194, kCGImagePropertyGPSLongitudeRef: "W",
      ],
      kCGImagePropertyIPTCDictionary: [
        kCGImagePropertyIPTCObjectName: title, kCGImagePropertyIPTCCaptionAbstract: desc,
        kCGImagePropertyIPTCKeywords: kws, kCGImagePropertyIPTCCopyrightNotice: rights,
      ],
    ])

  let b320 = CGRect(x: 0, y: 0, width: 320, height: 240)
  try writeFixture(
    patch(0.12, 0.68, 0.22, b320), to: e2eDir.appendingPathComponent("day1/IMG_0001.heic"), uti: .heic, cs: sRGB,
    format: .RGBA8)
  try writeFixture(
    patch(0.15, 0.32, 0.82, b320), to: e2eDir.appendingPathComponent("day2/IMG_0001.jpg"), uti: .jpeg, cs: sRGB,
    format: .RGBA8)
  let bWM = CGRect(x: 0, y: 0, width: 240, height: 60)
  let badge = patch(0.95, 0.90, 0.10, CGRect(x: 16, y: 14, width: 208, height: 32), cs: sRGB)
    .composited(over: patch(1, 1, 1, bWM, cs: sRGB)).cropped(to: bWM)
  try writeFixture(badge, to: e2eDir.appendingPathComponent("watermark_badge.png"), uti: .png, cs: sRGB, format: .RGBA8)

  let rels = ["hdr_meta_source.tif", "day1/IMG_0001.heic", "day2/IMG_0001.jpg", "watermark_badge.png"]
  let hashes = Dictionary(uniqueKeysWithValues: try rels.map { ($0, try sha256Hex(e2eDir.appendingPathComponent($0))) })
  let enc = JSONEncoder()
  enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  try enc.encode(FixtureManifest(files: hashes)).write(to: e2eDir.appendingPathComponent("manifest.json"))
}

private func headroom(_ img: CIImage) -> Double {
  var dec = 0.0
  if #available(macOS 15.0, *) { dec = Double(img.contentHeadroom) }
  let p: [String: Any] = [kCIInputImageKey: img, kCIInputExtentKey: CIVector(cgRect: img.extent)]
  guard let out = CIFilter(name: "CIAreaMaximum", parameters: p)?.outputImage else { return dec }
  var px = [Float](repeating: 0, count: 4)
  ctx.render(
    out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf,
    colorSpace: linSRGB)
  return max(dec, Double(max(px[0], px[1], px[2])))
}

private func metaStr(_ meta: CGImageMetadata?, _ path: String) -> String? {
  meta.flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, path as CFString) as String? }
}

private func inspectFile(_ path: String) -> ImageInspection {
  let url = URL(fileURLWithPath: path)
  var isDir: ObjCBool = false
  guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
    return ImageInspection(path: path)
  }
  let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
  var r = ImageInspection(path: path, exists: true, fileSize: sz, sha256: try? sha256Hex(url))
  guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return r }

  r.uti = CGImageSourceGetType(src) as String?
  let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
  let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
  let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
  let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any]
  let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
  let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil)

  r.width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
  r.height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
  r.bitDepth = (props[kCGImagePropertyDepth] as? NSNumber)?.intValue
  r.profileName = props[kCGImagePropertyProfileName] as? String
  r.cameraMake = tiff?[kCGImagePropertyTIFFMake] as? String
  r.cameraModel = tiff?[kCGImagePropertyTIFFModel] as? String
  r.focalLength = (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
  r.fNumber = (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
  r.iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue
  r.gpsLatitude = (gps?[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue
  r.gpsLongitude = (gps?[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue
  r.hasGPS = (r.gpsLatitude != nil && r.gpsLongitude != nil) || metaStr(meta, "exif:GPSLatitude") != nil
  r.title =
    (iptc?[kCGImagePropertyIPTCObjectName] as? String) ?? metaStr(meta, "dc:title[1]") ?? metaStr(meta, "dc:title")
  r.description =
    (iptc?[kCGImagePropertyIPTCCaptionAbstract] as? String)
    ?? metaStr(meta, "dc:description[1]") ?? metaStr(meta, "dc:description")
  r.copyright =
    (iptc?[kCGImagePropertyIPTCCopyrightNotice] as? String)
    ?? (tiff?[kCGImagePropertyTIFFCopyright] as? String) ?? metaStr(meta, "dc:rights[1]") ?? metaStr(meta, "dc:rights")
  r.dcFormat = metaStr(meta, "dc:format")
  var kw = Set((iptc?[kCGImagePropertyIPTCKeywords] as? [String]) ?? [])
  if let one = iptc?[kCGImagePropertyIPTCKeywords] as? String { kw.insert(one) }
  for i in 1...16 { if let v = metaStr(meta, "dc:subject[\(i)]") { kw.insert(v) } else { break } }
  r.keywords = kw.sorted()

  if #available(macOS 15.0, *),
    let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap) as? [CFString: Any]
  {
    r.hasISOGainMap = true
    if let desc = aux[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any] {
      r.gainMapWidth = desc["Width" as CFString] as? Int
      r.gainMapHeight = desc["Height" as CFString] as? Int
      if let pf = (desc["PixelFormat" as CFString] as? NSNumber)?.uint32Value {
        r.gainMapFourCC = String(
          decoding: [UInt8((pf >> 24) & 255), UInt8((pf >> 16) & 255), UInt8((pf >> 8) & 255), UInt8(pf & 255)],
          as: UTF8.self)
      }
    }
    if let mv = aux[kCGImageAuxiliaryDataInfoMetadata], CFGetTypeID(mv as CFTypeRef) == CGImageMetadataGetTypeID() {
      let ch = (0..<3).filter {
        CGImageMetadataCopyTagWithPath(
          mv as! CGImageMetadata, nil, "HDRToneMap:ChannelMetadata[\($0)].GainMapMin" as CFString) != nil
      }.count
      if ch > 0 { r.gainMapChannels = ch }
    }
  }
  if let base = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
    let bhr = headroom(base)
    r.baseHeadroom = bhr
    if let gm = CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .auxiliaryHDRGainMap: true]) {
      r.hasISOGainMap = true
      r.gainMapWidth = r.gainMapWidth ?? Int(gm.extent.width.rounded())
      r.gainMapHeight = r.gainMapHeight ?? Int(gm.extent.height.rounded())
      if #available(macOS 14.0, *) { r.hdrHeadroom = headroom(base.applyingGainMap(gm)) }
    } else if bhr > 1.01 {
      r.hdrHeadroom = bhr
    }
  }
  return r
}

private func regionRMSE(_ a: CIImage, _ b: CIImage, cs: CGColorSpace) -> (top: Double, bottom: Double) {
  let w = Int(a.extent.width.rounded())
  let h = Int(a.extent.height.rounded())
  var bufA = [UInt16](repeating: 0, count: w * h * 4)
  var bufB = [UInt16](repeating: 0, count: w * h * 4)
  bufA.withUnsafeMutableBytes {
    ctx.render(a, toBitmap: $0.baseAddress!, rowBytes: w * 8, bounds: a.extent, format: .RGBA16, colorSpace: cs)
  }
  bufB.withUnsafeMutableBytes {
    ctx.render(b, toBitmap: $0.baseAddress!, rowBytes: w * 8, bounds: b.extent, format: .RGBA16, colorSpace: cs)
  }
  let topEnd = h / 2
  let botStart = Int((Double(h) * 0.65).rounded())
  var topSq = 0.0
  var topN = 0
  var botSq = 0.0
  var botN = 0
  for row in 0..<h where row < topEnd || row >= botStart {
    for col in 0..<w {
      let idx = (row * w + col) * 4
      for ch in 0..<3 {
        let d = (Double(bufA[idx + ch]) - Double(bufB[idx + ch])) / 65535.0
        if row < topEnd {
          topSq += d * d
          topN += 1
        } else {
          botSq += d * d
          botN += 1
        }
      }
    }
  }
  return (sqrt(topSq / Double(max(topN, 1))), sqrt(botSq / Double(max(botN, 1))))
}

private func diffWatermark(_ controlPath: String, _ watermarkedPath: String) throws -> WatermarkDiff {
  let baseOpts: [CIImageOption: Any] = [.applyOrientationProperty: true]
  let gmOpts: [CIImageOption: Any] = [.applyOrientationProperty: true, .auxiliaryHDRGainMap: true]
  guard
    #available(macOS 14.0, *),
    let cSDR = CIImage(contentsOf: URL(fileURLWithPath: controlPath), options: baseOpts),
    let wSDR = CIImage(contentsOf: URL(fileURLWithPath: watermarkedPath), options: baseOpts),
    let cGM = CIImage(contentsOf: URL(fileURLWithPath: controlPath), options: gmOpts),
    let wGM = CIImage(contentsOf: URL(fileURLWithPath: watermarkedPath), options: gmOpts),
    cSDR.extent.size == wSDR.extent.size
  else { throw ToolError.failed("Cannot decode matching SDR+gainMap pair") }
  let sdr = regionRMSE(cSDR, wSDR, cs: sRGB)
  let hdr = regionRMSE(cSDR.applyingGainMap(cGM), wSDR.applyingGainMap(wGM), cs: pq2100)
  return WatermarkDiff(
    width: Int(wSDR.extent.width.rounded()), height: Int(wSDR.extent.height.rounded()),
    sdrTopRMSE: sdr.top, sdrBottomRMSE: sdr.bottom, hdrTopRMSE: hdr.top, hdrBottomRMSE: hdr.bottom)
}

do {
  let args = Array(CommandLine.arguments.dropFirst())
  switch args.first {
  case "generate-fixtures" where args.count == 2: try generateFixtures(in: args[1])
  case "inspect" where args.count >= 2: try printJSON(args.dropFirst().map(inspectFile))
  case "diff-watermark" where args.count == 3: try printJSON(try diffWatermark(args[1], args[2]))
  default: throw ToolError.failed(usage)
  }
} catch {
  FileHandle.standardError.write(Data("error: \(error)\n".utf8))
  exit(1)
}
