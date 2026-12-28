import Foundation

/// Pure-Swift ISOBMFF / HEIF muxer that combines a hardware-encoded primary
/// HEIC, a hardware-encoded Gain Map HEIC, and an ISO 21496-1 `tmap` derived
/// item into one Adaptive HDR HEIC container.
///
/// We mux the container directly instead of using `libheif` because `libheif`
/// lacks a VideoToolbox encoder backend and its C API cannot write `grpl/altr`
/// boxes or toggle `infe` hidden flags (leaving the gain map visible as a
/// second gallery image and `tmap` invisible to Core Image).
enum ISOBMFFGainMapMuxer {
  private struct RawBox {
    let type: String
    let fullBoxBytes: Data
    let payload: Data
  }

  private struct InfeRecord {
    var itemID: UInt32
    var protectionIndex: UInt16
    var itemType: String
    var hidden: Bool
    var tailBytes: Data
  }

  private struct IrefRecord {
    var refType: String
    var fromID: UInt32
    var toIDs: [UInt32]
  }

  private struct IpmaAssoc {
    var propIndex: Int
    var essential: Bool
  }

  private struct ItemDataSource {
    enum Storage {
      case mdat(Data)
      case idat(Data)
    }
    var itemID: UInt32
    var dataReferenceIndex: UInt16
    var storage: Storage
  }

  private struct ParsedHEIF {
    var majorBrand: String = "heic"
    var minorVersion: UInt32 = 0
    var compatBrands: [String] = []
    var hdlrBox: Data = Data()
    var dinfBox: Data = Data()
    var pitmID: UInt32 = 0
    var infes: [InfeRecord] = []
    var irefs: [IrefRecord] = []
    var ipcoBoxes: [RawBox] = []
    var ipma: [UInt32: [IpmaAssoc]] = [:]
    var idatPayload: Data = Data()
    var itemSources: [UInt32: ItemDataSource] = [:]
  }

  static func mux(
    primaryHEIC: Data,
    gainMapHEIC: Data,
    toneMapPayload: Data,
    alternateNCLX: (primaries: UInt16, transfer: UInt16, matrix: UInt16)
  ) throws -> Data {
    let pri = try parseHEIF(primaryHEIC)
    let gm = try parseHEIF(gainMapHEIC)

    var maxItemID = pri.infes.map(\.itemID).max() ?? 1
    func nextID() -> UInt32 {
      maxItemID += 1
      return maxItemID
    }

    // ImageIO emits a single `hvc1` item for small images and a `grid` derived
    // item referencing `dimg` tiles (e.g. 512x512 or 1024x960) for larger ones.
    let gmRootOldID = gm.pitmID
    guard let gmRootInfe = gm.infes.first(where: { $0.itemID == gmRootOldID })
    else {
      throw HEIFEncodingError.gainMapAuthoringFailed(
        "Gain map primary item \(gmRootOldID) not found")
    }
    let gmTileOldIDs: [UInt32]
    if gmRootInfe.itemType == "grid" {
      gmTileOldIDs =
        gm.irefs.first(where: {
          $0.refType == "dimg" && $0.fromID == gmRootOldID
        })?.toIDs ?? []
      if gmTileOldIDs.isEmpty {
        throw HEIFEncodingError.gainMapAuthoringFailed(
          "Gain map grid has no dimg tile references")
      }
    } else {
      gmTileOldIDs = []
    }

    var gmOldToNewID: [UInt32: UInt32] = [:]
    for oldTid in gmTileOldIDs {
      gmOldToNewID[oldTid] = nextID()
    }
    let gmRootNewID = nextID()
    gmOldToNewID[gmRootOldID] = gmRootNewID
    let tmapID = nextID()
    let altrGroupID = nextID()

    var outInfes = pri.infes
    var outSources = pri.itemSources
    let gmImportOldIDs = gmTileOldIDs + [gmRootOldID]

    // Every gain-map tile and grid item must be marked hidden (`flags = 1`),
    // while the derived `tmap` item must remain visible (`flags = 0`).
    for oldID in gmImportOldIDs {
      guard
        var infe = gm.infes.first(where: { $0.itemID == oldID }),
        var src = gm.itemSources[oldID]
      else {
        throw HEIFEncodingError.gainMapAuthoringFailed(
          "Missing gain map item \(oldID)")
      }
      let newID = gmOldToNewID[oldID]!
      infe.itemID = newID
      infe.hidden = true
      outInfes.append(infe)
      src.itemID = newID
      outSources[newID] = src
    }

    outInfes.append(
      InfeRecord(
        itemID: tmapID,
        protectionIndex: 0,
        itemType: "tmap",
        hidden: false,
        tailBytes: Data([0])))
    outSources[tmapID] = ItemDataSource(
      itemID: tmapID,
      dataReferenceIndex: 0,
      storage: .idat(toneMapPayload))

    var outIpco: [Data] = pri.ipcoBoxes.map(\.fullBoxBytes)
    var outIpma = pri.ipma

    func appendOrReuseProperty(_ boxBytes: Data) -> Int {
      if let existingIdx = outIpco.firstIndex(of: boxBytes) {
        return existingIdx + 1
      }
      outIpco.append(boxBytes)
      return outIpco.count
    }

    let isMonoGainMap =
      !toneMapPayload.isEmpty && ((toneMapPayload[5] & 0x80) == 0)
    // `GainMapGenerator.encode` tags the pixel buffer as sRGB for a zero-copy
    // VideoToolbox pass-through, so `gm`'s `colr` box carries sRGB transfer=13.
    // Replace it with Unspecified primaries/transfer (2, 2); otherwise Core
    // Image applies an sRGB EOTF (`x^2.2`) to the normalized [0, 1] gain values
    // and darkens reconstructed HDR highlights by ~20 dB. Preserve `clap` on
    // odd-sized subsampled gain maps so tile padding is cropped accurately.
    let gmColrBox = buildNclxColrBox(
      primaries: 2,
      transfer: 2,
      matrix: isMonoGainMap ? 2 : 6,
      fullRange: true)
    let gmColrIdx = appendOrReuseProperty(gmColrBox)

    for oldID in gmImportOldIDs {
      let newID = gmOldToNewID[oldID]!
      let oldAssocs = gm.ipma[oldID] ?? []
      var newAssocs: [IpmaAssoc] = []
      for assoc in oldAssocs {
        guard assoc.propIndex >= 1, assoc.propIndex <= gm.ipcoBoxes.count else {
          continue
        }
        let propBox = gm.ipcoBoxes[assoc.propIndex - 1]
        if oldID == gmRootOldID && propBox.type == "irot" {
          continue
        }
        if propBox.type == "colr" {
          newAssocs.append(
            IpmaAssoc(propIndex: gmColrIdx, essential: assoc.essential))
          continue
        }
        let newIdx = appendOrReuseProperty(propBox.fullBoxBytes)
        newAssocs.append(
          IpmaAssoc(propIndex: newIdx, essential: assoc.essential))
      }
      outIpma[newID] = newAssocs
    }

    let altColrBox = buildNclxColrBox(
      primaries: alternateNCLX.primaries,
      transfer: alternateNCLX.transfer,
      matrix: alternateNCLX.matrix,
      fullRange: true)
    let altColrIdx = appendOrReuseProperty(altColrBox)
    let pixi10Idx = appendOrReuseProperty(buildPixiBox(bits: [10, 10, 10]))

    var tmapAssocs: [IpmaAssoc] = [
      IpmaAssoc(propIndex: altColrIdx, essential: true)
    ]
    let priAssocs = pri.ipma[pri.pitmID] ?? []
    for assoc in priAssocs {
      let pbox = pri.ipcoBoxes[assoc.propIndex - 1]
      if pbox.type == "ispe" {
        tmapAssocs.append(
          IpmaAssoc(propIndex: assoc.propIndex, essential: false))
      }
    }
    tmapAssocs.append(IpmaAssoc(propIndex: pixi10Idx, essential: false))
    for assoc in priAssocs {
      let pbox = pri.ipcoBoxes[assoc.propIndex - 1]
      if pbox.type == "irot" || pbox.type == "imir" || pbox.type == "clap" {
        tmapAssocs.append(
          IpmaAssoc(propIndex: assoc.propIndex, essential: true))
      }
    }
    outIpma[tmapID] = tmapAssocs

    // Ordering matters in two places:
    // 1. `dimg` from `tmap` must list `[primary, gainMap]` in that exact order.
    // 2. `grpl/altr` lists `[tmap, primary]` so HDR-capable readers prefer `tmap`
    //    while legacy readers fall back to `pitm`.
    var outIrefs: [IrefRecord] = []
    for var ref in pri.irefs {
      if ref.refType == "cdsc",
        ref.toIDs.contains(pri.pitmID),
        !ref.toIDs.contains(tmapID)
      {
        ref.toIDs.append(tmapID)
      }
      outIrefs.append(ref)
    }
    if !gmTileOldIDs.isEmpty {
      outIrefs.append(
        IrefRecord(
          refType: "dimg",
          fromID: gmRootNewID,
          toIDs: gmTileOldIDs.map { gmOldToNewID[$0]! }))
    }
    outIrefs.append(
      IrefRecord(
        refType: "dimg",
        fromID: tmapID,
        toIDs: [pri.pitmID, gmRootNewID]))

    var compat = pri.compatBrands
    for brand in ["mif1", "tmap", "heix", "heic"]
    where !compat.contains(brand) {
      compat.append(brand)
    }
    let ftypBox = buildFtypBox(
      major: "heix",
      minor: pri.minorVersion,
      compat: compat)

    let orderedIDs = outInfes.map(\.itemID).sorted()
    var idatData = Data()
    var idatRanges: [UInt32: (offset: UInt32, length: UInt32)] = [:]
    var mdatData = Data()
    var mdatRelRanges: [UInt32: (relOffset: UInt32, length: UInt32)] = [:]

    for iid in orderedIDs {
      guard let src = outSources[iid] else { continue }
      switch src.storage {
      case .idat(let bytes):
        let off = UInt32(idatData.count)
        idatData.append(bytes)
        idatRanges[iid] = (off, UInt32(bytes.count))
      case .mdat(let bytes):
        let off = UInt32(mdatData.count)
        mdatData.append(bytes)
        mdatRelRanges[iid] = (off, UInt32(bytes.count))
      }
    }

    let pitmBox = buildPitmBox(itemID: pri.pitmID)
    let iinfBox = buildIinfBox(infes: outInfes)
    let irefBox = buildIrefBox(irefs: outIrefs)
    let iprpBox = buildIprpBox(
      ipcoBoxes: outIpco,
      ipma: outIpma,
      orderedIDs: orderedIDs)
    let grplBox = buildGrplAltrBox(
      groupID: altrGroupID,
      entities: [tmapID, pri.pitmID])
    let idatBox = idatData.isEmpty ? Data() : makeBox("idat", payload: idatData)

    // `iloc` entries with `construction_method = 0` store absolute file byte
    // offsets into `mdat`, which sits after `meta` (and therefore after `iloc`
    // itself). Because `buildIlocBox` uses fixed 4-byte offsets and lengths,
    // a dummy pass with offset 0 gives the exact `meta` size for the real pass.
    let dummyIloc = buildIlocBox(
      orderedIDs: orderedIDs,
      sources: outSources,
      idatRanges: idatRanges,
      mdatRelRanges: mdatRelRanges,
      mdatPayloadFileOffset: 0)
    let metaWithoutIloc =
      pri.hdlrBox + pri.dinfBox + pitmBox + iinfBox + irefBox + iprpBox
      + grplBox + idatBox
    let metaTotalSize = 12 + metaWithoutIloc.count + dummyIloc.count
    let mdatHeaderSize = (8 + mdatData.count > Int(UInt32.max)) ? 16 : 8
    let mdatPayloadFileOffset = UInt32(
      ftypBox.count + metaTotalSize + mdatHeaderSize)

    let finalIloc = buildIlocBox(
      orderedIDs: orderedIDs,
      sources: outSources,
      idatRanges: idatRanges,
      mdatRelRanges: mdatRelRanges,
      mdatPayloadFileOffset: mdatPayloadFileOffset)
    precondition(finalIloc.count == dummyIloc.count)

    let metaBox = makeFullBox(
      "meta",
      version: 0,
      flags: 0,
      payload: metaWithoutIloc + finalIloc)
    let mdatBox = makeBox("mdat", payload: mdatData)

    var finalFile = Data(
      capacity: ftypBox.count + metaBox.count + mdatBox.count)
    finalFile.append(ftypBox)
    finalFile.append(metaBox)
    finalFile.append(mdatBox)
    return finalFile
  }

  private static func parseHEIF(_ fileData: Data) throws -> ParsedHEIF {
    var out = ParsedHEIF()
    var rawIlocEntries:
      [(
        itemID: UInt32,
        method: UInt8,
        dataRef: UInt16,
        extents: [(offset: Int, length: Int)]
      )] = []

    for box in iterateBoxes(in: fileData, range: 0..<fileData.count) {
      switch box.type {
      case "ftyp":
        guard box.payload.count >= 8 else {
          throw HEIFEncodingError.gainMapAuthoringFailed("Short ftyp box")
        }
        out.majorBrand = ascii4(box.payload, 0)
        out.minorVersion = readU32(box.payload, 4)
        var pos = 8
        while pos + 4 <= box.payload.count {
          out.compatBrands.append(ascii4(box.payload, pos))
          pos += 4
        }
      case "meta":
        guard box.payload.count >= 4 else {
          throw HEIFEncodingError.gainMapAuthoringFailed("Short meta box")
        }
        for mbox in iterateBoxes(in: box.payload, range: 4..<box.payload.count) {
          switch mbox.type {
          case "hdlr":
            out.hdlrBox = mbox.fullBoxBytes
          case "dinf":
            out.dinfBox = mbox.fullBoxBytes
          case "pitm":
            let ver = mbox.payload[0]
            out.pitmID =
              ver == 0
              ? UInt32(readU16(mbox.payload, 4))
              : readU32(mbox.payload, 4)
          case "iinf":
            let ver = mbox.payload[0]
            let start = ver == 0 ? 6 : 8
            for ibox in iterateBoxes(
              in: mbox.payload,
              range: start..<mbox.payload.count) where ibox.type == "infe"
            {
              let iver = ibox.payload[0]
              let flags = readU32(ibox.payload, 0) & 0x00FF_FFFF
              let hidden = (flags & 1) != 0
              if iver == 2 {
                out.infes.append(
                  InfeRecord(
                    itemID: UInt32(readU16(ibox.payload, 4)),
                    protectionIndex: readU16(ibox.payload, 6),
                    itemType: ascii4(ibox.payload, 8),
                    hidden: hidden,
                    tailBytes: Data(ibox.payload[12...])))
              } else if iver == 3 {
                out.infes.append(
                  InfeRecord(
                    itemID: readU32(ibox.payload, 4),
                    protectionIndex: readU16(ibox.payload, 8),
                    itemType: ascii4(ibox.payload, 10),
                    hidden: hidden,
                    tailBytes: Data(ibox.payload[14...])))
              }
            }
          case "iref":
            let ver = mbox.payload[0]
            for rbox in iterateBoxes(
              in: mbox.payload,
              range: 4..<mbox.payload.count)
            {
              if ver == 0 {
                let fromID = UInt32(readU16(rbox.payload, 0))
                let cnt = Int(readU16(rbox.payload, 2))
                let tos = (0..<cnt).map {
                  UInt32(readU16(rbox.payload, 4 + $0 * 2))
                }
                out.irefs.append(
                  IrefRecord(refType: rbox.type, fromID: fromID, toIDs: tos))
              } else {
                let fromID = readU32(rbox.payload, 0)
                let cnt = Int(readU16(rbox.payload, 4))
                let tos = (0..<cnt).map { readU32(rbox.payload, 6 + $0 * 4) }
                out.irefs.append(
                  IrefRecord(refType: rbox.type, fromID: fromID, toIDs: tos))
              }
            }
          case "iprp":
            for pbox in iterateBoxes(
              in: mbox.payload,
              range: 0..<mbox.payload.count)
            {
              if pbox.type == "ipco" {
                out.ipcoBoxes = iterateBoxes(
                  in: pbox.payload,
                  range: 0..<pbox.payload.count)
              } else if pbox.type == "ipma" {
                let ver = pbox.payload[0]
                let flags = readU32(pbox.payload, 0) & 0x00FF_FFFF
                let entryCount = Int(readU32(pbox.payload, 4))
                var p = 8
                for _ in 0..<entryCount {
                  let iid: UInt32
                  if ver < 1 {
                    iid = UInt32(readU16(pbox.payload, p))
                    p += 2
                  } else {
                    iid = readU32(pbox.payload, p)
                    p += 4
                  }
                  let assocCnt = Int(pbox.payload[p])
                  p += 1
                  var assocs: [IpmaAssoc] = []
                  for _ in 0..<assocCnt {
                    if (flags & 1) != 0 {
                      let v = readU16(pbox.payload, p)
                      p += 2
                      assocs.append(
                        IpmaAssoc(
                          propIndex: Int(v & 0x7FFF),
                          essential: (v & 0x8000) != 0))
                    } else {
                      let v = pbox.payload[p]
                      p += 1
                      assocs.append(
                        IpmaAssoc(
                          propIndex: Int(v & 0x7F),
                          essential: (v & 0x80) != 0))
                    }
                  }
                  out.ipma[iid] = assocs
                }
              }
            }
          case "idat":
            out.idatPayload = mbox.payload
          case "iloc":
            rawIlocEntries = parseIloc(mbox.payload)
          default:
            break
          }
        }
      default:
        break
      }
    }

    for entry in rawIlocEntries {
      var combined = Data()
      for (off, len) in entry.extents {
        if entry.method == 1 {
          guard off >= 0, off + len <= out.idatPayload.count else {
            throw HEIFEncodingError.gainMapAuthoringFailed(
              "Out-of-bounds idat extent")
          }
          combined.append(out.idatPayload.subdata(in: off..<(off + len)))
        } else if entry.method == 0 {
          guard off >= 0, off + len <= fileData.count else {
            throw HEIFEncodingError.gainMapAuthoringFailed(
              "Out-of-bounds mdat extent")
          }
          combined.append(fileData.subdata(in: off..<(off + len)))
        } else {
          throw HEIFEncodingError.gainMapAuthoringFailed(
            "Unsupported iloc method \(entry.method)")
        }
      }
      out.itemSources[entry.itemID] = ItemDataSource(
        itemID: entry.itemID,
        dataReferenceIndex: entry.dataRef,
        storage: entry.method == 1 ? .idat(combined) : .mdat(combined))
    }
    return out
  }

  private static func parseIloc(
    _ payload: Data
  ) -> [(
    itemID: UInt32,
    method: UInt8,
    dataRef: UInt16,
    extents: [(offset: Int, length: Int)]
  )] {
    let ver = payload[0]
    let offsetSize = Int(payload[4] >> 4)
    let lengthSize = Int(payload[4] & 0xF)
    let baseOffsetSize = Int(payload[5] >> 4)
    let indexSize = (ver == 1 || ver == 2) ? Int(payload[5] & 0xF) : 0
    var p = 6
    let itemCount: Int
    if ver < 2 {
      itemCount = Int(readU16(payload, p))
      p += 2
    } else {
      itemCount = Int(readU32(payload, p))
      p += 4
    }
    func readVar(_ count: Int) -> Int {
      var v = 0
      for _ in 0..<count {
        v = (v << 8) | Int(payload[p])
        p += 1
      }
      return v
    }
    var entries:
      [(
        itemID: UInt32,
        method: UInt8,
        dataRef: UInt16,
        extents: [(offset: Int, length: Int)]
      )] = []
    for _ in 0..<itemCount {
      let iid = UInt32(readVar(ver < 2 ? 2 : 4))
      var method: UInt8 = 0
      if ver == 1 || ver == 2 {
        method = UInt8(readU16(payload, p) & 0xF)
        p += 2
      }
      let dref = readU16(payload, p)
      p += 2
      let baseOff = readVar(baseOffsetSize)
      let extCnt = Int(readU16(payload, p))
      p += 2
      var exts: [(Int, Int)] = []
      for _ in 0..<extCnt {
        if indexSize > 0 { _ = readVar(indexSize) }
        let eoff = readVar(offsetSize)
        let elen = readVar(lengthSize)
        exts.append((baseOff + eoff, elen))
      }
      entries.append((iid, method, dref, exts))
    }
    return entries
  }

  private static func buildFtypBox(
    major: String,
    minor: UInt32,
    compat: [String]
  ) -> Data {
    var p = Data()
    p.append(major.data(using: .isoLatin1)!)
    putU32(&p, minor)
    for c in compat { p.append(c.data(using: .isoLatin1)!) }
    return makeBox("ftyp", payload: p)
  }

  private static func buildPitmBox(itemID: UInt32) -> Data {
    var p = Data()
    putU16(&p, UInt16(itemID))
    return makeFullBox("pitm", version: 0, flags: 0, payload: p)
  }

  private static func buildIinfBox(infes: [InfeRecord]) -> Data {
    var p = Data()
    putU16(&p, UInt16(infes.count))
    for infe in infes.sorted(by: { $0.itemID < $1.itemID }) {
      var ip = Data()
      putU16(&ip, UInt16(infe.itemID))
      putU16(&ip, infe.protectionIndex)
      ip.append(infe.itemType.data(using: .isoLatin1)!)
      ip.append(infe.tailBytes)
      p.append(
        makeFullBox(
          "infe",
          version: 2,
          flags: infe.hidden ? 1 : 0,
          payload: ip))
    }
    return makeFullBox("iinf", version: 0, flags: 0, payload: p)
  }

  private static func buildIrefBox(irefs: [IrefRecord]) -> Data {
    var p = Data()
    for ref in irefs {
      var rp = Data()
      putU16(&rp, UInt16(ref.fromID))
      putU16(&rp, UInt16(ref.toIDs.count))
      for tid in ref.toIDs { putU16(&rp, UInt16(tid)) }
      p.append(makeBox(ref.refType, payload: rp))
    }
    return makeFullBox("iref", version: 0, flags: 0, payload: p)
  }

  private static func buildIprpBox(
    ipcoBoxes: [Data],
    ipma: [UInt32: [IpmaAssoc]],
    orderedIDs: [UInt32]
  ) -> Data {
    var ipcoPayload = Data()
    for b in ipcoBoxes { ipcoPayload.append(b) }
    let ipcoBox = makeBox("ipco", payload: ipcoPayload)

    let wideIndex = ipcoBoxes.count > 127
    let activeIDs = orderedIDs.filter { !(ipma[$0] ?? []).isEmpty }
    var ipmaPayload = Data()
    putU32(&ipmaPayload, UInt32(activeIDs.count))
    for iid in activeIDs {
      putU16(&ipmaPayload, UInt16(iid))
      let assocs = ipma[iid]!
      ipmaPayload.append(UInt8(assocs.count))
      for assoc in assocs {
        if wideIndex {
          let v =
            UInt16(assoc.propIndex & 0x7FFF) | (assoc.essential ? 0x8000 : 0)
          putU16(&ipmaPayload, v)
        } else {
          let v = UInt8(assoc.propIndex & 0x7F) | (assoc.essential ? 0x80 : 0)
          ipmaPayload.append(v)
        }
      }
    }
    let ipmaBox = makeFullBox(
      "ipma",
      version: 0,
      flags: wideIndex ? 1 : 0,
      payload: ipmaPayload)
    return makeBox("iprp", payload: ipcoBox + ipmaBox)
  }

  private static func buildGrplAltrBox(
    groupID: UInt32,
    entities: [UInt32]
  ) -> Data {
    var ap = Data()
    putU32(&ap, groupID)
    putU32(&ap, UInt32(entities.count))
    for eid in entities { putU32(&ap, eid) }
    let altrBox = makeFullBox("altr", version: 0, flags: 0, payload: ap)
    return makeBox("grpl", payload: altrBox)
  }

  private static func buildIlocBox(
    orderedIDs: [UInt32],
    sources: [UInt32: ItemDataSource],
    idatRanges: [UInt32: (offset: UInt32, length: UInt32)],
    mdatRelRanges: [UInt32: (relOffset: UInt32, length: UInt32)],
    mdatPayloadFileOffset: UInt32
  ) -> Data {
    let locatedIDs = orderedIDs.filter { sources[$0] != nil }
    var p = Data()
    p.append(0x44)
    p.append(0x00)
    putU16(&p, UInt16(locatedIDs.count))
    for iid in locatedIDs {
      let src = sources[iid]!
      putU16(&p, UInt16(iid))
      switch src.storage {
      case .idat:
        putU16(&p, 1)
        putU16(&p, src.dataReferenceIndex)
        putU16(&p, 1)
        let r = idatRanges[iid]!
        putU32(&p, r.offset)
        putU32(&p, r.length)
      case .mdat:
        putU16(&p, 0)
        putU16(&p, src.dataReferenceIndex)
        putU16(&p, 1)
        let r = mdatRelRanges[iid]!
        putU32(&p, mdatPayloadFileOffset + r.relOffset)
        putU32(&p, r.length)
      }
    }
    return makeFullBox("iloc", version: 1, flags: 0, payload: p)
  }

  private static func buildNclxColrBox(
    primaries: UInt16,
    transfer: UInt16,
    matrix: UInt16,
    fullRange: Bool
  ) -> Data {
    var p = Data("nclx".utf8)
    putU16(&p, primaries)
    putU16(&p, transfer)
    putU16(&p, matrix)
    p.append(fullRange ? 0x80 : 0x00)
    return makeBox("colr", payload: p)
  }

  private static func buildPixiBox(bits: [UInt8]) -> Data {
    var p = Data([UInt8(bits.count)])
    p.append(contentsOf: bits)
    return makeFullBox("pixi", version: 0, flags: 0, payload: p)
  }

  private static func iterateBoxes(in data: Data, range: Range<Int>) -> [RawBox] {
    var out: [RawBox] = []
    var pos = range.lowerBound
    while pos + 8 <= range.upperBound {
      let sz32 = Int(readU32(data, pos))
      let btype = ascii4(data, pos + 4)
      var hdr = 8
      var boxLen = sz32
      if sz32 == 1 {
        guard pos + 16 <= range.upperBound else { break }
        boxLen = Int(readU64(data, pos + 8))
        hdr = 16
      } else if sz32 == 0 {
        boxLen = range.upperBound - pos
      }
      guard boxLen >= hdr, pos + boxLen <= range.upperBound else { break }
      let full = data.subdata(in: pos..<(pos + boxLen))
      let payload = data.subdata(in: (pos + hdr)..<(pos + boxLen))
      out.append(RawBox(type: btype, fullBoxBytes: full, payload: payload))
      pos += boxLen
    }
    return out
  }

  private static func makeBox(_ type: String, payload: Data) -> Data {
    let total = 8 + payload.count
    var out = Data()
    if total <= Int(UInt32.max) {
      putU32(&out, UInt32(total))
      out.append(type.data(using: .isoLatin1)!)
    } else {
      putU32(&out, 1)
      out.append(type.data(using: .isoLatin1)!)
      var be64 = UInt64(16 + payload.count).bigEndian
      withUnsafeBytes(of: &be64) { out.append(contentsOf: $0) }
    }
    out.append(payload)
    return out
  }

  private static func makeFullBox(
    _ type: String,
    version: UInt8,
    flags: UInt32,
    payload: Data
  ) -> Data {
    var fp = Data(capacity: 4 + payload.count)
    let vf = (UInt32(version) << 24) | (flags & 0x00FF_FFFF)
    putU32(&fp, vf)
    fp.append(payload)
    return makeBox(type, payload: fp)
  }

  private static func ascii4(_ data: Data, _ offset: Int) -> String {
    let base = data.startIndex + offset
    return String(data: data[base..<(base + 4)], encoding: .isoLatin1) ?? "????"
  }

  private static func readU16(_ data: Data, _ offset: Int) -> UInt16 {
    let b = data.startIndex + offset
    return (UInt16(data[b]) << 8) | UInt16(data[b + 1])
  }

  private static func readU32(_ data: Data, _ offset: Int) -> UInt32 {
    let b = data.startIndex + offset
    return (UInt32(data[b]) << 24) | (UInt32(data[b + 1]) << 16)
      | (UInt32(data[b + 2]) << 8) | UInt32(data[b + 3])
  }

  private static func readU64(_ data: Data, _ offset: Int) -> UInt64 {
    (UInt64(readU32(data, offset)) << 32) | UInt64(readU32(data, offset + 4))
  }

  private static func putU16(_ data: inout Data, _ value: UInt16) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
  }

  private static func putU32(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
  }
}
