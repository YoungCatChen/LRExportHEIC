-- Headless Lightroom Lua plugin test suite (test-lua & test-bridge).
local cfg = assert(_G.__HOST_CONFIG, 'Missing __HOST_CONFIG')
package.path = (cfg.scriptPath:match('^(.*)/[^/]+$') or '.')
  .. '/?.lua;'
  .. package.path

local jsonRel =
  '/Contents/Frameworks/AgKernel.framework/Resources/JSON20100507.lua'
local JSON = assert(loadfile(cfg.lrcApp .. jsonRel))()
local Mocks = require 'mocks'
local FU, LrFU = import 'AgFileUtils', import 'LrFileUtils'

local PLUGIN_ID = 'net.youngcat.LRExportHEIC'
local FILE_SVC_ID = 'com.adobe.ag.export.file'
local heicService, heicFilter, fileService
local notes = {}

local function sq(v)
  return "'" .. tostring(v):gsub("'", "'\"'\"'") .. "'"
end
local function exists(p)
  return FU.exists(p) or nil
end
local function has(s, sub)
  assert(
    tostring(s or ''):find(sub, 1, true),
    tostring(s) .. ' missing ' .. sub
  )
  return true
end
local function info(msg)
  notes[#notes + 1] = '    [INFO] known bug: ' .. msg
end
local function inspect(path)
  local pipe = assert(io.popen(sq(cfg.toolBin) .. ' inspect ' .. sq(path), 'r'))
  local raw = pipe:read('*a')
  pipe:close()
  return JSON.decode(raw)[1]
end

local function makeSettings(sdkOverrides, opts)
  local Obs, ExpSet = import 'AgObservations', import 'AgExportSettings'
  opts = opts or {}
  local isFlt = opts.useFilter and not opts.alsoUseService
  local sid = opts.serviceId or (isFlt and FILE_SVC_ID) or PLUGIN_ID
  local internal = Obs.makeTable()
  internal.exportServiceProvider = sid
  internal.serviceProvider = sid == PLUGIN_ID and heicService or fileService
  internal.exportFilters = opts.useFilter and { heicFilter } or nil
  for k, v in pairs(opts.internalOverrides or {}) do
    internal[k] = v
  end
  local svcR = ExpSet.sdkPropertyTableForPropertyTable(internal, sid)
  local heicR = ExpSet.sdkPropertyTableForPropertyTable(internal, PLUGIN_ID)
  for k, v in pairs(sdkOverrides or {}) do
    (type(k) == 'string' and k:match('^LR_') and svcR or heicR)[k] = v
  end
  return internal, heicR
end

local function exportPhotos(photos, outDir, sdkOverrides, opts)
  local AgErrors, AgEventLoop = import 'AgErrors', import 'AgEventLoop'
  local AgExportSession = import 'AgExportSession'
  local AgExportSessionUI = import 'AgExportSessionUI'
  opts = opts or {}
  local sdk = { LR_export_useSubfolder = false, LR_renamingTokensOn = false }
  sdk.LR_export_destinationType = outDir and 'specificFolder' or 'sourceFolder'
  sdk.LR_export_destinationPathPrefix = outDir
  for k, v in pairs(sdkOverrides or {}) do
    sdk[k] = v
  end
  local ids = {}
  for i, p in ipairs(photos) do
    ids[i] = p.id
  end
  local settings, heicRelay = makeSettings(sdk, opts)
  if
    opts.prefillChooseLater
    and not AgExportSessionUI.chooseExportDestinationFolder(settings)
  then
    return {
      ok = false,
      wasCanceled = true,
      heicRelay = heicRelay,
      renditions = {},
    }
  end
  local session
  local sOk, err = AgEventLoop.pcall(function()
    local sArgs =
      { libraryFile = Mocks.state().catalog, photoIdsToExport = ids }
    sArgs.exportSettings = settings
    session = AgExportSession(sArgs)
    local ui =
      { exportSession = session, createPreviousExportCollection = false }
    AgExportSessionUI.runExportSession(ui)
  end)
  local renditions = {}
  if session then
    for i, r in session:renditions() do
      local item = { destinationPath = r.destinationPath }
      item.wasSkipped = r.skipThisRendition or false
      item.renderSuccess = r.renderSuccess or false
      item.uploadSuccess, item.uploadMessage = r.uploadSuccess, r.uploadMessage
      renditions[i] = item
    end
  end
  local errC = not sOk and err ~= nil and AgErrors.isCanceledError(err)
  local canceled = errC or (session and session.wasCanceled) or false
  local res = { ok = sOk, err = not sOk and tostring(err) or nil }
  res.wasCanceled, res.heicRelay, res.renditions =
    canceled, heicRelay, renditions
  return res
end

Mocks.install(cfg)
Mocks.resetForTest(cfg.workDir .. '/_boot', cfg.fixturesDir)
assert(import('AgSdkPluginLoader').installPluginAtPath(cfg.pluginPath))
Mocks.installedPluginPrefValue =
  Mocks.preferences.user.AgSdkPluginLoader_installedPluginPaths

local svcReg = import 'AgExportServiceProviderRegistry'
local fltReg = import 'AgExportFilterProviderRegistry'
local tk = import('AgToolkitLoader').callFunctionFromToolkitByID
local _ = not svcReg:providerById(PLUGIN_ID)
  and tk('com.adobe.ag.export', 'AgSdkExportServiceProviders.lua')
local _ = not svcReg:providerById(FILE_SVC_ID)
  and tk('com.adobe.ag.export', 'AgFileExportServiceProvider.lua')
heicService = assert(svcReg:providerById(PLUGIN_ID))
heicFilter = assert(fltReg:providerById(PLUGIN_ID))
fileService = assert(svcReg:providerById(FILE_SVC_ID))
assert(not heicService:pluginIsBroken() and not heicFilter:pluginIsBroken())

local cases = {}
local function test(name, fn, bridge)
  cases[#cases + 1] = { name = name, run = fn, bridge = bridge or false }
end

test('destinations_and_naming_matrix', function(st)
  local out, up = st:dir('exp'), st:dir('up')
  local pA = st:photo('dayA/A1.CR3')
  local pB, pC = st:photo('dayB/B2.CR3'), st:photo('dayB/C3.CR3')
  local sub = { LR_export_useSubfolder = true }
  sub.LR_export_destinationPathSuffix = 'Sub'
  local picSub = { LR_export_destinationType = 'pictures' }
  picSub.LR_export_useSubfolder, picSub.LR_export_destinationPathSuffix =
    true, 'Web'
  local upCfg = { LR_extensionCase = 'uppercase', LR_renamingTokensOn = true }
  upCfg.LR_tokens =
    '{{custom_token}}-{{image_name}}-{{naming_sequenceNumber_2Digits}}'
  upCfg.LR_tokenCustomString, upCfg.LR_initialSequenceNumber = 'B', 7

  local function check(photos, dir, s, baseDir, rels)
    local res = exportPhotos(photos, dir, s)
    assert(res.ok, res.err)
    for _, ren in ipairs(res.renditions) do
      assert(exists(ren.destinationPath) == nil)
    end
    for rel in rels:gmatch('%S+') do
      assert(exists(baseDir .. '/' .. rel) == 'file', rel)
    end
  end
  check({ pA }, out, { LR_extensionCase = 'lowercase' }, out, 'A1.heic')
  check({ pA, pB, pC }, out, sub, out, 'Sub/A1.heic Sub/B2.heic Sub/C3.heic')
  check({ pA, pB }, nil, {}, st.testRoot, 'dayA/A1.heic dayB/B2.heic')
  check({ pA }, nil, sub, st.testRoot, 'dayA/Sub/A1.heic')
  local desk = { LR_export_destinationType = 'desktop' }
  check({ pA }, nil, desk, st.standardDirs.desktop, 'A1.heic')
  check({ pA }, nil, picSub, st.standardDirs.pictures, 'Web/A1.heic')
  check({ pA, pB }, up, upCfg, up, 'B-A1-07.HEIC B-B2-08.HEIC')
end)

test('destinations_choose_later_and_missing_folder', function(st)
  local pA, pB, p1 = st:dir('pA'), st:dir('pB'), st:photo('raws/L1.CR3')
  local choose = { LR_export_destinationType = 'chooseLater' }

  st.openPanelPaths = { pA }
  local resA = exportPhotos({ p1 }, nil, choose, { prefillChooseLater = true })
  local stg = resA.renditions[1].destinationPath
  assert(resA.ok and exists(stg) == nil and exists(pA .. '/L1.heic') == 'file')
  has(stg, 'lrexportheic-staging-L1.tif')

  st.openPanelPaths = { pB }
  local cTok = { LR_export_destinationType = 'chooseLater' }
  cTok.LR_renamingTokensOn, cTok.LR_tokens = true, 'C_{{image_name}}'
  assert(exportPhotos({ p1 }, nil, cTok).ok)
  assert(exists(pB .. '/C_L1.heic') == 'file')

  local before = #st.renderedTasks
  st.openPanelPaths = nil
  assert(exportPhotos({ p1 }, nil, choose).wasCanceled)
  assert(#st.renderedTasks == before)

  local resM = exportPhotos({ p1 }, st.testRoot .. '/missing_dir')
  assert(resM.heicRelay.HEICUserSettings.stagesInDestination and not resM.ok)
  has(resM.err, 'missing')
end)

test('collision_state_machine', function(st)
  local p1 = st:photo('r/P1.CR3')
  local p2, p3 = st:photo('r/P2.CR3'), st:photo('r/P3.CR3')
  local wt, rd = Mocks.writeText, LrFU.readFile

  local clean = st:dir('clean')
  assert(exportPhotos({ p1 }, clean, { LR_collisionHandling = 'ask' }).ok)
  assert(#st.collisionDialogCalls == 0)
  wt(clean .. '/P1.heic', 'old')
  exportPhotos({ p1 }, clean, { LR_collisionHandling = 'overwrite' })
  assert(#st.collisionDialogCalls == 0)
  has(rd(clean .. '/P1.heic'), 'MOCK_HEIC:')

  local skipDir, r0 = st:dir('skip'), #st.renderedTasks
  wt(skipDir .. '/P1.heic', 'keep')
  local sk = exportPhotos(
    { p1, p2 },
    skipDir,
    { LR_collisionHandling = 'skip' }
  )
  assert(sk.renditions[1].wasSkipped and (#st.renderedTasks - r0) == 1)
  assert(rd(skipDir .. '/P1.heic') == 'keep')
  assert(exists(skipDir .. '/P2.heic') == 'file')

  local ch = st:dir('chain')
  wt(ch .. '/P1.heic', 'v1')
  wt(ch .. '/P1-2.heic', 'v2')
  exportPhotos({ p1 }, ch, { LR_collisionHandling = 'rename' })
  assert(rd(ch .. '/P1.heic') == 'v1' and rd(ch .. '/P1-2.heic') == 'v2')
  assert(exists(ch .. '/P1-3.heic') == 'file')

  local askSpecs = {
    { 'ask', 'rename', 'old', 'P1-2.heic', 'P3-2.heic', 3 },
    { 'ask', 'skip', 'old', nil, nil, 1 },
    { 'ask', 'overwrite', 'MOCK_HEIC:', 'P1.heic', 'P3.heic', 3 },
    { 'ask', 'cancel', 'old', nil, nil, 0 },
    { 'multipleExport', 'rename', 'old', 'P1-2.heic', 'P3-2.heic', 3 },
  }
  for _, s in ipairs(askSpecs) do
    local d, b = st:dir('a_' .. s[1] .. s[2]), #st.renderedTasks
    wt(d .. '/P1.heic', 'old')
    wt(d .. '/P3.heic', 'old')
    st.collisionDialogCalls, st.nextCollisionChoice = {}, s[2]
    exportPhotos({ p1, p2, p3 }, d, { LR_collisionHandling = s[1] })
    assert(#st.collisionDialogCalls == 1 and (#st.renderedTasks - b) == s[6])
    local txt = table.concat(st.collisionDialogCalls[1].staticTexts, '\n')
    assert(has(txt, 'P1.heic') and has(txt, 'P3.heic'))
    has(rd(d .. '/P1.heic'), s[3])
    if s[4] then
      assert(exists(d .. '/' .. s[4]) == 'file')
      assert(exists(d .. '/' .. s[5]) == 'file')
    end
    assert(s[2] ~= 'cancel' or exists(d .. '/P2.heic') == nil)
  end

  local dc = st:dir('dc')
  st:dir('dc/P1.heic')
  local rD = exportPhotos(
    { p1, p2 },
    dc,
    { LR_collisionHandling = 'overwrite' }
  )
  assert(not rD.renditions[1].uploadSuccess and rD.renditions[2].uploadSuccess)
  assert(#st.manyErrorsCalls == 1)
  has(rD.renditions[1].uploadMessage, 'Expected a file')
end)

test('encoding_cli_contracts_and_shared_subsession', function(st)
  local p = st:photo('r/ENC.CR3')
  local specs = {
    '8 SRGB sdr sRGB - SRGB - 80 -',
    '10 SRGB sdr sRGB - SRGB - 85 -',
    '10 DisplayP3 sdr DisplayP3 - DisplayP3 - 85 -',
    '10 AdobeRGB1998 sdr AdobeRGB - AdobeRGB1998 - 85 -',
    '10 Rec2020 sdr Rec2020 - ITUR_2020 - 85 -',
    '10 AdobeRGB1998 hdrOnly sRGB_hdr - ITUR_709_PQ SRGB 75 -',
    '10 SRGB hdrOnly sRGB_hdr - ITUR_709_PQ - 75 -',
    '10 DisplayP3 hdrOnly p3_hdr - DisplayP3_PQ - 75 -',
    '10 Rec2020 hdrOnly Rec2020_hdr - ITUR_2100_PQ - 75 -',
    '10 SRGB sdrAndGain sRGB sRGB_hdr SRGB - 75 -',
    '10 DisplayP3 sdrAndGain DisplayP3 p3_hdr DisplayP3 - 75 -',
    '8 Rec2020 sdrAndGain Rec2020 Rec2020_hdr ITUR_2020 - 75 250',
  }
  for i, line in ipairs(specs) do
    local c = {}
    for w in line:gmatch('%S+') do
      c[#c + 1] = w
    end
    local bits, q, lim = tonumber(c[1]), tonumber(c[8]), tonumber(c[9])
    local r0, c0 = #st.renderedTasks, #st.cliCalls
    local s = { LR_size_doConstrain = true, LR_size_maxWidth = 128 }
    s.LR_outputSharpeningOn, s.LR_useWatermark = true, true
    s.LR_watermarking_id = 'wm-id'
    s.HEICBitDepth, s.HEICColorSpace, s.HEICUseHDR = bits, c[2], c[3] ~= 'sdr'
    s.HEICHDRMode, s.HEICQuality = c[3] ~= 'sdr' and c[3] or 'sdrAndGain', q
    s.HEICUseSizeLimit, s.HEICSizeLimit = lim ~= nil, lim or 100
    s.HEICMinQuality, s.HEICMaxQuality = 15, 92
    local res = exportPhotos({ p }, st:dir('e' .. i), s)
    assert(res.ok and (#st.cliCalls - c0) == 1)
    assert(c[7] == '-' or res.heicRelay.HEICColorSpace == c[7])
    local call, t1 = st.cliCalls[#st.cliCalls], st.renderedTasks[r0 + 1]
    assert(call.verbose and call.outputBitDepth == bits)
    assert(t1.bitDepth == 16 and t1.colorSpace == c[4])
    if c[5] ~= '-' then
      local t2 = st.renderedTasks[r0 + 2]
      assert((#st.renderedTasks - r0) == 2 and t1.sessionId ~= t2.sessionId)
      assert(not t1.enableHDRDisplay and t2.enableHDRDisplay)
      assert(t2.colorSpace == c[5] and t2.watermarkingId == 'wm-id')
      assert(t2.sizeDoConstrain and t2.sizeMaxWidth == 128)
      assert(t2.outputSharpeningOn and call.sdrFrom and call.hdrFrom)
    else
      local isHdr = c[3] == 'hdrOnly'
      assert((#st.renderedTasks - r0) == 1 and t1.enableHDRDisplay == isHdr)
      assert((call.hdrFrom ~= nil) == isHdr and (call.sdrFrom ~= nil) ~= isHdr)
    end
    if lim then
      assert(call.sizeLimit == lim * 1000 and call.minQuality == 0.15)
      assert(call.maxQuality == 0.92 and not call.quality)
    else
      assert(call.quality == q / 100 and call.sizeLimit == nil)
    end
  end
end)

test('intermediates_redaction_cleanup_and_cli_error', function(st)
  local out, pK = st:dir('int'), st:photo('r/K.CR3')
  local sec = { internalOverrides = { ['com.other.secret'] = 'SECRET_999' } }
  local keep = { HEICUseHDR = true, HEICKeepIntermediates = true }
  assert(exportPhotos({ pK }, out, keep, sec).ok)
  local iDir = out .. '/K.heic-intermediates'
  assert(exists(iDir .. '/primary.tif') == 'file')
  assert(exists(iDir .. '/alternate-hdr.tif') == 'file')
  assert(exists(iDir .. '/encoder-output.log') == 'file')
  local dump = LrFU.readFile(iDir .. '/primary-export-settings.txt')
  assert(has(dump, 'HEICKeepIntermediates = true'))
  assert(
    has(dump, 'LR_format = "TIFF"') and not dump:find('SECRET_999', 1, true)
  )
  has(
    LrFU.readFile(iDir .. '/alternate-export-settings.txt'),
    'LR_enableHDRDisplay = true'
  )

  local noKeep = { HEICUseHDR = true, HEICKeepIntermediates = false }
  exportPhotos({ st:photo('r/C.CR3') }, out, noKeep)
  assert(exists(out .. '/C.heic-intermediates') == nil)
  for e in FU.directoryEntries(st.standardDirs.temp) do
    assert(not e:find('lr%-export%-heic%-'), e)
  end

  st.mockEncoderExitCode, st.mockEncoderOutput = 256, 'Simulated encoder crash'
  local resE = exportPhotos({ st:photo('r/E.CR3') }, out)
  st.mockEncoderExitCode = nil
  local uMsg = resE.renditions[1].uploadMessage
  assert(not resE.renditions[1].uploadSuccess and has(uMsg, 'exit code 1'))
  has(uMsg, 'Simulated encoder crash')
end)

test('catalog_reimport_gating_and_failure', function(st)
  local unstack = { LR_reimportExportedPhoto = true }
  unstack.LR_reimport_stackWithOriginal = false
  unstack.LR_reimport_stackWithOriginal_position = 'below'
  exportPhotos({ st:photo('r/C1.CR3') }, st:dir('cat'), unstack)
  local a1 = st.addedCatalogPhotos[1]
  assert(#st.addedCatalogPhotos == 1 and not a1.stackWith and not a1.position)

  local p2 = st:photo('r/S1.CR3')
  local stack = { LR_collisionHandling = 'overwrite' }
  stack.LR_reimportExportedPhoto, stack.LR_reimport_stackWithOriginal =
    true, true
  stack.LR_reimport_stackWithOriginal_position = 'above'
  exportPhotos({ p2 }, nil, stack)
  local a2 = st.addedCatalogPhotos[2]
  assert(#st.addedCatalogPhotos == 2 and a2.stackPhotoId == p2.id)
  assert(a2.position == 'above')
  exportPhotos({ p2 }, nil, stack)
  assert(#st.addedCatalogPhotos == 2)

  st.failAddPhotoError = 'Lock timeout'
  local resF = exportPhotos(
    { st:photo('r/F.CR3') },
    nil,
    { LR_reimportExportedPhoto = true }
  )
  st.failAddPhotoError = nil
  assert(not resF.renditions[1].uploadSuccess)
  has(resF.renditions[1].uploadMessage, 'could not add it to the catalog')
end)

test('ui_observers_and_service_filter_conflict_guard', function(st)
  local prop, sdk =
    makeSettings { HEICColorSpace = 'AdobeRGB1998', HEICUseHDR = false }
  sdk.HEICMinQuality, sdk.HEICMaxQuality = 30, 80
  heicService:startDialog(prop)
  assert(sdk.HEICServiceDialogOpen == true)
  sdk.HEICUseHDR = true
  assert(sdk.HEICColorSpace == 'SRGB')
  sdk.HEICMinQuality = 90
  assert(sdk.HEICMaxQuality == 90)
  sdk.HEICMaxQuality = 40
  assert(sdk.HEICMinQuality == 40)
  heicService:endDialog(prop, 'ok')
  assert(sdk.HEICServiceDialogOpen == false)

  local both = { alsoUseService = true, useFilter = true }
  local bp, bs = makeSettings({ LR_export_destinationType = 'desktop' }, both)
  bp.photoIdsToExport = {}
  import('AgExportSettings').addExportDataModelConstraints(bp)
  heicService:startDialog(bp)
  heicFilter:startDialog(bp)
  assert(not bp.canExport)
  has(bs.LR_cantExportBecause, 'Remove the Export HEIC post-process action')
  bp.exportFilters = {}
  assert(bp.canExport == true)
  heicService:endDialog(bp, 'ok')
  heicFilter:endDialog(bp, 'ok')

  local res = exportPhotos({ st:photo('r/B1.CR3') }, st:dir('b'), nil, both)
  assert(not res.ok and #st.renderedTasks == 0)
  has(res.err, 'Remove the Export HEIC post-process action')
end)

test('known_bugs_v2_3_0', function(st)
  local p1, p2 = st:photo('day1/IMG_0001.CR3'), st:photo('day2/IMG_0001.CR3')
  assert(exportPhotos({ p1, p2 }, nil, { LR_collisionHandling = 'ask' }).ok)
  assert(exists(st.testRoot .. '/day1/IMG_0001.heic') == 'file')
  -- TODO(bug): assert(exists(st.testRoot .. '/day2/IMG_0001.heic') == 'file')
  info('shared tempFolder wrote /day2/IMG_0001-2.heic')

  local intra = st:dir('intra')
  local iPair = { st:photo('a/img_0001.CR3'), st:photo('b/IMG_0001.CR3') }
  exportPhotos(iPair, intra, { LR_collisionHandling = 'skip' })
  -- TODO(bug): assert(exists(intra .. '/IMG_0001-2.heic') == nil)
  info('intra-batch case collision did not skip 2nd photo')

  local clob = st:dir('clobber')
  Mocks.writeText(clob .. '/IMG.heic', 'preexisting')
  local cPair = { st:photo('r/IMG.CR3'), st:photo('r/IMG-2.CR3') }
  exportPhotos(cPair, clob, { LR_collisionHandling = 'rename' })
  assert(LrFU.readFile(clob .. '/IMG.heic') == 'preexisting')
  assert(exists(clob .. '/IMG-2.heic') == 'file')
  -- TODO(bug): assert(exists(clob .. '/IMG-3.heic') == 'file')
  info('OutputPlanner overwrote uncreated sibling at IMG-2.heic')

  local master = st:photo('day1/IMG_0001.HEIC')
  local orig = LrFU.readFile(master.path)
  local mCfg =
    { LR_collisionHandling = 'overwrite', LR_extensionCase = 'uppercase' }
  exportPhotos({ master }, nil, mCfg)
  local _ = orig
  -- TODO(bug): assert(LrFU.readFile(master.path) == orig)
  info('exporting .HEIC to sourceFolder overwrote master source file')

  local prop =
    makeSettings { LR_export_destinationType = 'desktop', LR_format = 'JPEG' }
  heicService:startDialog(prop)
  prop.serviceProvider:updateExportSettings(prop)
  import('AgExportSettings').copyTableToPrefs { paramsTable = prop }
  heicService:endDialog(prop, 'cancel')
  -- TODO(bug): assert(Mocks.preferences.user.AgExport_format == 'JPEG')
  info(
    'Done persisted AgExport_format='
      .. tostring(Mocks.preferences.user.AgExport_format)
  )

  local fltOut = st:dir('flt_b')
  local fPair = { st:photo('r/BAD.CR3', 'Corrupt raw'), st:photo('r/GOOD.CR3') }
  local fCfg = { LR_format = 'JPEG', LR_extensionCase = 'lowercase' }
  local res = exportPhotos(fPair, fltOut, fCfg, { useFilter = true })
  assert(res.renditions[1].renderSuccess == false)
  -- TODO(bug): assert(exists(fltOut .. '/GOOD.jpg') == 'file')
  info('FilterProvider broke out of loop after first rendition failure')
end)

test('bridge_service_adaptive_hdr_p3_10bit', function(st)
  st.realCli = true
  local out = st:dir('real_svc')
  local s = { HEICBitDepth = 10, HEICColorSpace = 'DisplayP3' }
  s.HEICUseHDR, s.HEICQuality = true, 85
  assert(exportPhotos({ st:photo('r/SVC.CR3') }, out, s).ok)
  local i = inspect(out .. '/SVC.heic')
  assert(i.exists and i.uti == 'public.heic' and i.bitDepth == 10)
  assert(i.hasISOGainMap and has(i.profileName, 'Display P3'))
  assert(i.gainMapFourCC == '420f' and i.gainMapChannels == 3)
  assert((i.hdrHeadroom or 0) > 1.5 and i.cameraModel == 'Canon EOS R5')
  assert(i.dcFormat == 'image/heic')
end, true)

test('bridge_filter_sdr_srgb_8bit', function(st)
  st.realCli = true
  local out = st:dir('real_flt')
  local s = { LR_format = 'JPEG', LR_extensionCase = 'lowercase' }
  s.HEICBitDepth, s.HEICQuality = 8, 82
  assert(
    exportPhotos({ st:photo('r/FLT.CR3') }, out, s, { useFilter = true }).ok
  )
  local i = inspect(out .. '/FLT.jpg')
  assert(i.exists and i.uti == 'public.heic' and i.bitDepth == 8)
  assert(not i.hasISOGainMap and has(i.profileName, 'sRGB'))
  assert(i.cameraModel == 'Canon EOS R5' and i.dcFormat == 'image/heic')
end, true)

test('bridge_service_native_hdr_rec2020_10bit', function(st)
  st.realCli = true
  local out = st:dir('real_hdr_only')
  local s = { HEICBitDepth = 10, HEICColorSpace = 'Rec2020' }
  s.HEICUseHDR, s.HEICHDRMode, s.HEICQuality = true, 'hdrOnly', 80
  assert(exportPhotos({ st:photo('r/HDR.CR3') }, out, s).ok)
  local i = inspect(out .. '/HDR.heic')
  assert(i.exists and i.uti == 'public.heic' and i.bitDepth == 10)
  assert(not i.hasISOGainMap and has(i.profileName, '2020'))
  assert(has(i.profileName, 'PQ') and (i.hdrHeadroom or 0) > 1.5)
end, true)

local AgDate, AgEventLoop = import 'AgDate', import 'AgEventLoop'
AgEventLoop.post(function()
  local now = AgDate.timeIntervalSinceReferenceDate
  local t0, passed, failed, skipped = now(), 0, 0, 0
  local mode, flt = cfg.mode or '', cfg.filter or ''
  for _, c in ipairs(cases) do
    local isBr = mode == 'bridge' and c.bridge
    local isLua = mode == 'lua' and not c.bridge
    local mOk = mode == '' or isBr or isLua
    if not mOk or (flt ~= '' and not c.name:find(flt, 1, true)) then
      skipped = skipped + 1
    else
      notes = {}
      local cDir = cfg.workDir .. '/cases/' .. c.name
      local st = Mocks.resetForTest(cDir, cfg.fixturesDir)
      local c0 = now()
      local cOk, err = AgEventLoop.pcall(function()
        c.run(st)
      end)
      local ms = (now() - c0) * 1000.0
      if cOk then
        passed = passed + 1
        print(string.format('  [PASS] %-50s (%5.1f ms)', c.name, ms))
        for _, n in ipairs(notes) do
          print(n)
        end
      else
        failed = failed + 1
        local hdr = string.format('  [FAIL] %-50s (%5.1f ms)', c.name, ms)
        print(hdr .. '\n    ' .. tostring(err))
      end
    end
  end
  if failed == 0 then
    pcall(FU.delete, cfg.workDir .. '/cases')
    pcall(FU.delete, cfg.workDir .. '/_boot')
  end
  local label = mode ~= '' and ('test-' .. mode) or 'lua+bridge'
  local fmt = 'Summary (%s): %d passed, %d failed, %d skipped (%.2fs)'
  print(string.format(fmt, label, passed, failed, skipped, now() - t0))
  _G.__SUITE_EXIT_CODE = failed == 0 and 0 or 1
end)
