-- Declarative E2E runner inside real Lightroom Classic via -runLua.
local LrApplication, LrDate = import 'LrApplication', import 'LrDate'
local LrExportSession = import 'LrExportSession'
local LrFileUtils, LrTasks = import 'LrFileUtils', import 'LrTasks'
local AgEventLoop, AgWorkspace = import 'AgEventLoop', import 'AgWorkspace'
local AgExportSession = import 'AgExportSession'
local AgExportSettings = import 'AgExportSettings'
local AgLrCatalog, AgLrPhoto = import 'AgLrCatalog', import 'AgLrPhoto'
local AgLrExportRendition = import 'AgLrExportRendition'
local AgLrExportSession = import 'AgLrExportSession'

local PLUGIN_ID = 'net.youngcat.LRExportHEIC'
local cfg = assert(_G.LRC_E2E_CONFIG)
local jsonRel =
  '/Contents/Frameworks/AgKernel.framework/Resources/JSON20100507.lua'
local JSON = assert(loadfile(cfg.lrcApp .. jsonRel))()

local logs, notes, toolSeq = {}, {}, 0
local function sq(v)
  return "'" .. tostring(v):gsub("'", "'\"'\"'") .. "'"
end
local function isTmp(p)
  return type(p) == 'string' and (p:find('^/tmp/') or p:find('^/private/tmp/'))
end
local function merge(a, b)
  local out = {}
  for k, v in pairs(a or {}) do
    out[k] = v
  end
  for k, v in pairs(b or {}) do
    out[k] = v
  end
  return out
end
local function has(x, sub)
  if type(x) == 'table' then
    for _, v in ipairs(x) do
      if v == sub then
        return true
      end
    end
    error('missing ' .. tostring(sub), 2)
  end
  assert(
    tostring(x or ''):lower():find(sub:lower(), 1, true),
    tostring(x) .. ' missing ' .. sub
  )
  return true
end
local function runTool(cmdArgs)
  toolSeq = toolSeq + 1
  local out = cfg.workDir .. '/t_' .. toolSeq .. '.json'
  local parts = { sq(cfg.toolBin) }
  for _, a in ipairs(cmdArgs) do
    parts[#parts + 1] = sq(a)
  end
  local cmd = table.concat(parts, ' ') .. ' > ' .. sq(out)
  assert(LrTasks.execute(cmd) == 0, 'heic-test-tool failed')
  return JSON.decode(LrFileUtils.readFile(out))
end
local function inspect(p)
  return runTool({ 'inspect', p })[1]
end

local function runExport(photos, outDir, overrides, useFilter)
  local _ = outDir and LrFileUtils.createAllDirectories(outDir)
  local base = {
    LR_exportServiceProvider = useFilter and 'com.adobe.ag.export.file'
      or PLUGIN_ID,
    LR_export_destinationType = outDir and 'specificFolder' or 'sourceFolder',
    LR_export_destinationPathPrefix = outDir,
    LR_export_useSubfolder = false,
    LR_collisionHandling = 'overwrite',
    LR_extensionCase = 'lowercase',
    LR_renamingTokensOn = false,
    LR_reimportExportedPhoto = false,
    LR_embeddedMetadataOption = 'all',
  }
  local s
  if useFilter then
    base.LR_format = 'JPEG'
    local reg = import 'AgExportFilterProviderRegistry'
    local flt = assert(reg:providerById(PLUGIN_ID))
    local ids, lib = AgLrPhoto:unwrapArray(photos)
    local internal = AgExportSettings.remapSdkSettingsTableToInternal(base)
    internal.exportFilters, internal.attatchErrorDialog = { flt }, true
    local relay =
      AgExportSettings.sdkPropertyTableForPropertyTable(internal, PLUGIN_ID)
    for k, v in pairs(overrides or {}) do
      relay[k] = v
    end
    local ag = AgExportSession {
      photoIdsToExport = ids,
      exportSettings = internal,
      libraryFile = lib,
    }
    s = LrExportSession { agExportSession = ag }
  else
    base.HEICQuality = 85
    local expCfg = merge(base, overrides)
    s = LrExportSession { photosToExport = photos, exportSettings = expCfg }
    local raw = AgLrExportSession:unwrap(s)
    if raw and raw.exportSettings then
      raw.exportSettings.attatchErrorDialog = true
    end
  end
  s:doExportOnCurrentTask()
  for _, r in s:renditions() do
    local raw = AgLrExportRendition:unwrap(r)
    if raw then
      assert(raw.uploadSuccess ~= false, tostring(raw.uploadMessage))
      local rFail = raw.renderDone and raw.renderSuccess == false
      assert(not (rFail and not raw.skipThisRendition), 'renderFailed')
    end
  end
end

local function checkHeic(path, w, h, bits, prof, gm, hdrMin)
  local f = inspect(path)
  assert(f.exists and f.uti == 'public.heic', 'missing HEIC: ' .. path)
  assert(not w or (f.width == w and f.height == h), 'dimensions')
  assert(
    (not bits or f.bitDepth == bits) and (not prof or has(f.profileName, prof))
  )
  assert(
    gm == nil or (f.hasISOGainMap == gm and (not gm or f.gainMapChannels == 3))
  )
  assert(not hdrMin or (f.hdrHeadroom or 0) > hdrMin)
  return f
end

LrTasks.startAsyncTask(function()
  local exitCode, t0 = 1, LrDate.currentTime()
  local ranOk, fatal = LrTasks.pcall(function()
    assert(isTmp(cfg.workDir))
    local prefs = import('AgPreferences').user
    prefs.exportFilesCompletionSoundName = ''
    prefs.AgTemplateBrowser_storePresetsWithCatalog = true

    local catalog
    for _ = 1, 150 do
      local cOk, c = pcall(LrApplication.activeCatalog)
      if cOk and c then
        catalog = c
        break
      end
      LrTasks.sleep(0.2)
    end
    assert(catalog and isTmp(catalog:getPath()))

    local rawCat = AgLrCatalog:unwrapNoThrow(catalog)
    if rawCat and rawCat.variables then
      rawCat.variables.AgLocation_askedToEnableReverseGeocoding = true
      rawCat.variables.AgLocation_enableReverseGeocoding = false
      local bOk, bMod = pcall(import, 'AgCatalogBackupServerMethods')
      if bOk and bMod and bMod.kBackupPeriodicityKey then
        rawCat.variables[bMod.kBackupPeriodicityKey] =
          'libraryBackupPeriodicity_never'
      end
    end
    assert(
      import('AgSdkPluginLoader').installPluginAtPath(cfg.pluginPath).enabled
    )

    local srcDir, expRoot = cfg.workDir .. '/sources', cfg.workDir .. '/exports'
    LrFileUtils.createAllDirectories(expRoot)
    local manifest =
      JSON.decode(LrFileUtils.readFile(srcDir .. '/manifest.json'))

    local hdrP, d1P, d2P
    catalog:withWriteAccessDo('Import', function()
      hdrP = catalog:addPhoto(srcDir .. '/hdr_meta_source.tif')
      d1P = catalog:addPhoto(srcDir .. '/day1/IMG_0001.heic')
      d2P = catalog:addPhoto(srcDir .. '/day2/IMG_0001.jpg')
      hdrP:setRawMetadata('title', 'Golden Gate HDR Test')
      hdrP:setRawMetadata('caption', 'Layer 2 automated HDR metadata caption')
      hdrP:setRawMetadata('copyright', 'Copyright 2026 LRExportHEIC Test')
      hdrP:setRawMetadata('rating', 4)
      local kw = catalog:createKeyword('lrc_catalog_kw', {}, true, nil, true)
      hdrP:addKeyword(kw)
      hdrP:applyDevelopSettings { HDREditMode = 1 }
    end, { timeout = 30 })
    LrTasks.sleep(0.5)

    local AgWatermarking = import 'AgWatermarking'
    AgWatermarking.watermarkFromID('__init__')
    local wm = AgWatermarking.createWatermark()
    local wi = { kind = 'image', imagePath = srcDir .. '/watermark_badge.png' }
    wi.anchor, wi.sizeKind, wi.sizeRelativeAmount = 'bottom', 'relative', 0.45
    wi.opacity, wi.orientation = 1, 'AB'
    wi.horizontalPadding, wi.verticalPadding = 0, 0.02
    wm.items[1] = wi
    local presets = assert(_G.AgWatermarking_watermarkPresets)
    local wmEntry = presets:addNewItem('Badge', wm)
    assert(wmEntry and isTmp(wmEntry.filepath))

    local rs = { LR_size_doConstrain = true, LR_size_resizeType = 'wh' }
    rs.LR_size_maxWidth, rs.LR_size_maxHeight = 160, 160
    rs.LR_size_units, rs.LR_size_doNotEnlarge = 'pixels', false
    rs.LR_outputSharpeningOn, rs.LR_outputSharpeningMedia = true, 'screen'
    rs.LR_outputSharpeningLevel = 2
    local adP3 = merge(rs, { HEICUseHDR = true, HEICColorSpace = 'DisplayP3' })
    adP3.HEICQuality = 88

    local function expHdr(tag, overrides)
      local dir = expRoot .. '/' .. tag
      runExport({ hdrP }, dir, overrides)
      return dir .. '/hdr_meta_source.heic'
    end

    local c04Out = expRoot .. '/c04/hdr_meta_source.heic'
    local function checkWM(out, minBot)
      local d = runTool { 'diff-watermark', c04Out, out }
      assert(d.sdrBottomRMSE >= minBot and d.hdrBottomRMSE >= minBot)
      assert(d.sdrTopRMSE <= 0.02 and d.hdrTopRMSE <= 0.02)
    end

    local cases = {}
    local function test(id, fn)
      cases[#cases + 1] = { id = id, fn = fn }
    end

    test('case01_sdr_8bit_srgb', function()
      local out = expHdr('c01', { HEICBitDepth = 8, HEICQuality = 82 })
      local f = checkHeic(out, 480, 360, 8, 'sRGB', false)
      assert((f.baseHeadroom or 0) <= 1.01)
    end)

    test('case02_sdr_10bit_p3_resize_sharpen', function()
      local sub = merge(rs, { LR_export_useSubfolder = true })
      sub.LR_export_destinationPathSuffix = 'sub_p3'
      sub.HEICColorSpace = 'DisplayP3'
      runExport({ hdrP }, expRoot .. '/c02', sub)
      local out = expRoot .. '/c02/sub_p3/hdr_meta_source.heic'
      checkHeic(out, 160, 120, 10, 'P3', false)
    end)

    test('case03_native_hdr_10bit_rec2020', function()
      local s = { HEICUseHDR = true, HEICHDRMode = 'hdrOnly' }
      s.HEICColorSpace = 'Rec2020'
      checkHeic(expHdr('c03', s), 480, 360, 10, 'PQ', false, 1.5)
    end)

    test('case04_adaptive_hdr_p3_resize_sharpen_no_wm', function()
      local out = expHdr('c04', merge(adP3, { HEICKeepIntermediates = true }))
      checkHeic(out, 160, 120, 10, 'P3', true, 1.5)
    end)

    test('case05_adaptive_hdr_graphic_watermark', function()
      local wmCfg = { HEICKeepIntermediates = true, LR_useWatermark = true }
      wmCfg.LR_watermarking_id = wmEntry.id
      local out = expHdr('c05', merge(adP3, wmCfg))
      checkHeic(out, 160, 120, 10, 'P3', true, 1.5)
      local pT = inspect(out .. '-intermediates/primary.tif')
      local aT = inspect(out .. '-intermediates/alternate-hdr.tif')
      assert(pT.exists and aT.exists and pT.width == aT.width)
      assert(pT.height == aT.height)
      checkWM(out, 0.05)
    end)

    test('case06_adaptive_hdr_text_watermark', function()
      local wmCfg = { LR_useWatermark = true }
      wmCfg.LR_watermarking_id = '<simpleCopyrightWatermark>'
      local out = expHdr('c06', merge(adP3, wmCfg))
      checkHeic(out, 160, 120, 10, 'P3', true, 1.5)
      assert(not LrFileUtils.exists(out .. '-intermediates'))
      checkWM(out, 0.01)
    end)

    test('case07_size_limited_adaptive_hdr', function()
      local lim = { HEICUseHDR = true, HEICColorSpace = 'DisplayP3' }
      lim.HEICUseSizeLimit, lim.HEICSizeLimit = true, 60
      local f = checkHeic(expHdr('c07', lim), 480, 360, 10, 'P3', true, 1.5)
      assert(f.fileSize > 0 and f.fileSize <= 60000)
    end)

    test('case08_metadata_all_keep_gps', function()
      local out =
        expHdr('c08', { HEICUseHDR = true, LR_removeLocationMetadata = false })
      local f = checkHeic(out, 480, 360, 10, nil, true)
      assert(f.dcFormat == 'image/heic' and f.iso == 400)
      assert(f.cameraModel == 'LRExportHEICCam Mark II')
      assert(math.abs((f.focalLength or 0) - 50) < 0.01)
      assert(math.abs((f.fNumber or 0) - 2.8) < 0.01)
      assert(f.hasGPS and math.abs(f.gpsLatitude - 37.7749) < 0.01)
      assert(math.abs(f.gpsLongitude - 122.4194) < 0.01)
      assert(has(f.title, 'Golden Gate HDR Test'))
      assert(has(f.description, 'Layer 2 automated HDR metadata caption'))
      assert(has(f.copyright, '2026 LRExportHEIC Test'))
      assert(has(f.keywords, 'hdrtest') and has(f.keywords, 'lrc_catalog_kw'))
    end)

    test('case09_metadata_all_strip_gps', function()
      local out =
        expHdr('c09', { HEICBitDepth = 8, LR_removeLocationMetadata = true })
      local f = checkHeic(out, 480, 360, 8)
      assert(f.dcFormat == 'image/heic' and not f.hasGPS)
      assert(f.cameraModel == 'LRExportHEICCam Mark II')
      assert(has(f.keywords, 'hdrtest') and has(f.keywords, 'lrc_catalog_kw'))
      has(f.copyright, '2026 LRExportHEIC Test')
    end)

    test('case10_metadata_copyright_only', function()
      local s =
        { HEICBitDepth = 8, LR_embeddedMetadataOption = 'copyrightOnly' }
      local f = checkHeic(expHdr('c10', s), 480, 360, 8)
      assert(f.dcFormat == 'image/heic' and not f.hasGPS and #f.keywords == 0)
      assert(f.cameraModel == nil and f.focalLength == nil)
      has(f.copyright, '2026 LRExportHEIC Test')
    end)

    test('case11a_reimport_specific_folder', function()
      local out =
        expHdr('c11a', { HEICBitDepth = 8, LR_reimportExportedPhoto = true })
      checkHeic(out, 480, 360, 8)
      assert(catalog:findPhotoByPath(out) ~= nil)
    end)

    local function runStack(photo, suf, expPos, origPos, outPath)
      local s = { HEICBitDepth = 8, LR_renamingTokensOn = true }
      s.LR_tokens = '{{image_name}}_' .. suf
      s.LR_reimportExportedPhoto, s.LR_reimport_stackWithOriginal = true, true
      s.LR_reimport_stackWithOriginal_position = suf
      runExport({ photo }, nil, s)
      checkHeic(outPath, nil, nil, 8)
      local ep = assert(catalog:findPhotoByPath(outPath))
      assert(ep:getRawMetadata('isInStackInFolder'))
      assert(ep:getRawMetadata('stackPositionInFolder') == expPos)
      assert(photo:getRawMetadata('stackPositionInFolder') == origPos)
    end

    test('case11b_reimport_stack_above', function()
      runStack(d2P, 'above', 1, 2, srcDir .. '/day2/IMG_0001_above.heic')
    end)

    test('case11c_reimport_stack_below', function()
      runStack(hdrP, 'below', 2, 1, srcDir .. '/hdr_meta_source_below.heic')
    end)

    test('case12_multi_folder_source_folder_collision', function()
      runExport(
        { d1P, d2P },
        nil,
        { HEICBitDepth = 8, LR_collisionHandling = 'rename' }
      )
      local origSha = inspect(srcDir .. '/day1/IMG_0001.heic').sha256
      assert(origSha == manifest.files['day1/IMG_0001.heic'])
      checkHeic(srcDir .. '/day1/IMG_0001-2.heic', 320, 240, 8)
      checkHeic(srcDir .. '/day2/IMG_0001.heic', 320, 240, 8)
    end)

    test('case13_legacy_export_filter', function()
      local s =
        { HEICUseHDR = true, HEICColorSpace = 'DisplayP3', HEICBitDepth = 10 }
      runExport({ hdrP }, expRoot .. '/c13', s, true)
      local f = checkHeic(
        expRoot .. '/c13/hdr_meta_source.jpg',
        480,
        360,
        10,
        'P3',
        true
      )
      assert(f.dcFormat == 'image/heic')
    end)

    test('case14_keep_intermediates_nonstandardized_path', function()
      local dir = cfg.privateWorkDir .. '/exports/c14'
      local s = { HEICUseHDR = true, HEICColorSpace = 'DisplayP3' }
      s.HEICKeepIntermediates = true
      runExport({ hdrP }, dir, s)
      local output = dir .. '/hdr_meta_source.heic'
      checkHeic(output, 480, 360, 10, 'P3', true)
      assert(inspect(output .. '-intermediates/primary.tif').bitDepth == 16)
      assert(
        inspect(output .. '-intermediates/alternate-hdr.tif').bitDepth == 16
      )
    end)

    local passed, failed = 0, 0
    for _, c in ipairs(cases) do
      notes = {}
      local c0 = LrDate.currentTime()
      local cOk, cErr = LrTasks.pcall(c.fn)
      local dt = LrDate.currentTime() - c0
      if cOk then
        passed = passed + 1
        logs[#logs + 1] = string.format('  [PASS] %-48s (%4.2fs)', c.id, dt)
        for _, n in ipairs(notes) do
          logs[#logs + 1] = n
        end
      else
        failed = failed + 1
        local hdr = string.format('  [FAIL] %-48s (%4.2fs)', c.id, dt)
        logs[#logs + 1] = hdr .. '\n    ' .. tostring(cErr)
      end
    end
    local sumFmt = 'Summary (test-e2e): %d passed, %d failed (%.2fs)'
    logs[#logs + 1] =
      string.format(sumFmt, passed, failed, LrDate.currentTime() - t0)
    exitCode = failed == 0 and 0 or 1
  end)

  if not ranOk then
    logs[#logs + 1] = 'FATAL: ' .. tostring(fatal)
    exitCode = 1
  end
  local lf = assert(io.open(cfg.workDir .. '/suite.log', 'w'))
  lf:write(table.concat(logs, '\n'), '\n')
  lf:close()
  local ef = assert(io.open(cfg.workDir .. '/exit_code', 'w'))
  ef:write(tostring(exitCode))
  ef:close()
  LrTasks.sleep(0.2)
  AgEventLoop.post(function()
    AgWorkspace.exitApplication(true)
  end)
end)
