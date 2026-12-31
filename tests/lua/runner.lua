-- Exercise the installed providers through Lightroom's export registry,
-- settings relay, batch sessions, dialogs and (in bridge mode) real encoder.
local cfg = assert(_G.__HOST_CONFIG, 'Missing __HOST_CONFIG')
package.path = (cfg.scriptPath:match('^(.*)/[^/]+$') or '.')
  .. '/?.lua;'
  .. package.path

local jsonRel =
  '/Contents/Frameworks/AgKernel.framework/Resources/JSON20100507.lua'
local JSON = assert(loadfile(cfg.lrcApp .. jsonRel))()
local Mocks = require 'mocks'
local FU = import 'AgFileUtils'

local PLUGIN_ID = 'net.youngcat.LRExportHEIC'
local FILE_SVC_ID = 'com.adobe.ag.export.file'
local heicService, heicFilter, fileService

local function sq(v)
  return "'" .. tostring(v):gsub("'", "'\"'\"'") .. "'"
end
local function exists(p)
  return FU.exists(p) or nil
end
local function inspect(path)
  local pipe = assert(io.popen(sq(cfg.toolBin) .. ' inspect ' .. sq(path), 'r'))
  local raw = pipe:read('*a')
  pipe:close()
  return JSON.decode(raw)[1]
end

-- Helper mirroring how Lightroom's Export Dialog builds its internal + SDK
-- relay property tables for Export Service and Export Filter providers.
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

-- Helper mirroring AgExportSessionUI's export flow against Mocks.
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
    not opts.skipPreSessionFolderCheck
    and not settings.serviceProvider:exportToTemporaryLocation()
  then
    local dt = settings.export_destinationType
    local pfx = settings.export_destinationPathPrefix
    if
      not dt
      or dt == 'chooseLater'
      or (dt == 'specificFolder' and not (pfx and exists(pfx)))
    then
      if not AgExportSessionUI.chooseExportDestinationFolder(settings) then
        return {
          ok = false,
          wasCanceled = true,
          heicRelay = heicRelay,
          renditions = {},
        }
      end
    end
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
  local errC = not sOk and err ~= nil and AgErrors.isCanceledError(err)
  local canceled = errC or (session and session.wasCanceled) or false
  return {
    ok = sOk,
    err = not sOk and tostring(err) or nil,
    wasCanceled = canceled,
    heicRelay = heicRelay,
    session = session,
  }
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

test('smoke_sdr_export', function(st)
  local out = st:dir('out')
  local p1 = st:photo('raws/IMG_0001.CR3')
  local res = exportPhotos(
    { p1 },
    out,
    { HEICBitDepth = 8, HEICQuality = 80, LR_extensionCase = 'lowercase' }
  )
  assert(res.ok, res.err)
  assert(exists(out .. '/IMG_0001.heic') == 'file')
end)

test('smoke_bridge_real_cli', function(st)
  st.realCli = true
  local out = st:dir('real_out')
  local p1 = st:photo('raws/IMG_0001.CR3')
  assert(
    exportPhotos(
      { p1 },
      out,
      { HEICBitDepth = 10, HEICColorSpace = 'DisplayP3', HEICUseHDR = true }
    ).ok
  )
  local info = inspect(out .. '/IMG_0001.heic')
  assert(info.exists and info.uti == 'public.heic' and info.bitDepth == 10)
  assert(info.hasISOGainMap)
end, true)

-- Shared helpers for the comprehensive suite below.
local function check(cond, msg, ...)
  if not cond then
    error(string.format(msg or 'check failed', ...), 2)
  end
end
local function eq(a, b, what)
  if a ~= b then
    error(
      string.format(
        '%s: expected %s, got %s',
        what or '?',
        tostring(b),
        tostring(a)
      ),
      2
    )
  end
end
local function ok(res)
  check(res.ok, 'export failed: %s', tostring(res.err))
  return res
end
local function readAll(p)
  local f = assert(io.open(p, 'rb'))
  local s = f:read('*a')
  f:close()
  return s
end
local function listDir(d)
  local out = {}
  if FU.exists(d) == 'directory' then
    for f in import('LrFileUtils').directoryEntries(d) do
      out[#out + 1] = f:match('[^/]+$')
    end
  end
  table.sort(out)
  return out
end
local function failures(st)
  local msgs = {}
  for _, call in ipairs(st.manyErrorsCalls) do
    for m in pairs(call.strings or {}) do
      msgs[#msgs + 1] = tostring(m)
    end
  end
  return msgs, #st.manyErrorsCalls
end
local function assertNoFailures(st)
  local msgs = failures(st)
  check(#msgs == 0, 'unexpected failures: %s', table.concat(msgs, ' | '))
end
local function assertFailureLike(st, pat)
  for _, m in ipairs((failures(st))) do
    if m:find(pat) then
      return m
    end
  end
  error(
    'no failure matching ' .. pat .. ': ' .. table.concat((failures(st)), ' | ')
  )
end
local function tempEntries(st)
  return listDir(st.standardDirs.temp)
end
local function assertTempClean(st)
  for _, task in ipairs(st.renderedTasks) do
    eq(exists(task.dstPath), nil, 'temporary TIFF removed: ' .. task.dstPath)
  end
  local left = {}
  for _, e in ipairs(tempEntries(st)) do
    if e:find('LRExportHEIC', 1, true) then
      left[#left + 1] = e
    end
  end
  check(#left == 0, 'temp leftovers: %s', table.concat(left, ', '))
end
local function sessionsUsed(st)
  local seen, n = {}, 0
  for _, t in ipairs(st.renderedTasks) do
    if not seen[t.sessionId] then
      seen[t.sessionId], n = true, n + 1
    end
  end
  return n
end
local function std(p)
  return import('LrPathUtils').standardizePath(p)
end
local function close(a, b)
  return math.abs((a or -1) - b) < 1e-9
end

-- Destinations & naming ----------------------------------------------------

test('dest_specific_folder_uppercase_extension', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/IMG_0001.CR3') }, out, {
    LR_extensionCase = 'uppercase',
  }))
  eq(exists(out .. '/IMG_0001.HEIC'), 'file', 'uppercase output')
  eq(#st.cliCalls, 1, 'cli calls')
  eq(
    std(st.cliCalls[1].outputPath),
    std(out .. '/IMG_0001.HEIC'),
    'cli output path'
  )
  assertNoFailures(st)
  assertTempClean(st)
end)

test('dest_specific_folder_subfolder', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    LR_export_useSubfolder = true,
    LR_export_destinationPathSuffix = 'Sub Dir',
  }))
  eq(exists(out .. '/Sub Dir/A.heic'), 'file', 'subfolder output')
end)

test('dest_specific_folder_empty_suffix_ignored', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    LR_export_useSubfolder = true,
    LR_export_destinationPathSuffix = '',
  }))
  eq(exists(out .. '/A.heic'), 'file', 'no subfolder for empty suffix')
end)

test('dest_choose_later_uses_picked_folder', function(st)
  local picked = st:dir('picked')
  st.openPanelPaths = { picked }
  ok(exportPhotos({ st:photo('raws/A.CR3') }, nil, {
    LR_export_destinationType = 'chooseLater',
    LR_export_useSubfolder = true,
    LR_export_destinationPathSuffix = 'ignored',
  }))
  eq(exists(picked .. '/A.heic'), 'file', 'chooseLater output')
  eq(exists(picked .. '/ignored'), nil, 'subfolder disabled by chooseLater')
end)

test('dest_choose_later_cancel_renders_nothing', function(st)
  st.openPanelPaths = nil
  local res = exportPhotos({ st:photo('raws/A.CR3') }, nil, {
    LR_export_destinationType = 'chooseLater',
  })
  check(res.wasCanceled, 'should be canceled')
  eq(#st.renderedTasks, 0, 'renders')
  eq(#st.cliCalls, 0, 'cli calls')
end)

test('dest_missing_specific_folder_prompts', function(st)
  local picked = st:dir('picked')
  st.openPanelPaths = { picked }
  ok(exportPhotos({ st:photo('raws/A.CR3') }, st.testRoot .. '/nope'))
  eq(exists(picked .. '/A.heic'), 'file', 'picked folder used')
end)

test('dest_missing_folder_without_prompt_fails_cleanly', function(st)
  local res = exportPhotos(
    { st:photo('raws/A.CR3') },
    st.testRoot .. '/nope',
    nil,
    { skipPreSessionFolderCheck = true }
  )
  check(not res.ok or #st.manyErrorsCalls > 0, 'should fail')
  eq(#st.cliCalls, 0, 'cli calls')
  eq(exists(st.testRoot .. '/nope'), nil, 'missing folder not created')
  assertTempClean(st)
end)

test('dest_source_folder_with_subfolder', function(st)
  local p1 = st:photo('day1/IMG_0001.CR3')
  ok(exportPhotos({ p1 }, nil, {
    LR_export_useSubfolder = true,
    LR_export_destinationPathSuffix = 'heic',
  }))
  eq(exists(st.testRoot .. '/day1/heic/IMG_0001.heic'), 'file', 'output')
end)

for _, kind in ipairs { 'desktop', 'documents', 'home', 'pictures' } do
  test('dest_standard_folder_' .. kind, function(st)
    ok(exportPhotos({ st:photo('raws/A.CR3') }, nil, {
      LR_export_destinationType = kind,
    }))
    eq(exists(st.standardDirs[kind] .. '/A.heic'), 'file', kind)
  end)
end

test('dest_standard_folder_videos', function(st)
  st.standardDirs.videos = st:dir('std/videos')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, nil, {
    LR_export_destinationType = 'videos',
  }))
  eq(exists(st.standardDirs.videos .. '/A.heic'), 'file', 'videos')
end)

test('naming_tokens_custom_text', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    LR_renamingTokensOn = true,
    LR_tokens = '{{custom_token}}-{{image_name}}',
    LR_tokenCustomString = 'Trip',
  }))
  eq(exists(out .. '/Trip-A.heic'), 'file', 'tokens output')
end)

test('naming_tokens_sequence_matches_lightroom', function(st)
  local out = st:dir('out')
  local photos = { st:photo('a/X.CR3'), st:photo('b/Y.CR3') }
  ok(exportPhotos(photos, out, {
    LR_renamingTokensOn = true,
    LR_tokens = 'shot-{{naming_sequenceNumber_3Digits}}',
  }))
  eq(exists(out .. '/shot-001.heic'), 'file', 'seq 1')
  eq(exists(out .. '/shot-002.heic'), 'file', 'seq 2')
end)

test('naming_tokens_empty_result_native_underscore', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    LR_renamingTokensOn = true,
    LR_tokens = '{{custom_token}}',
    LR_tokenCustomString = '',
  }))
  local files = listDir(out)
  eq(#files, 1, 'one output')
  eq(files[1], '_.heic', 'native safe empty name')
end)

test('naming_long_utf8_with_collision_suffix', function(st)
  local out = st:dir('out')
  local stem = string.rep('猫', 83)
  Mocks.writeText(out .. '/' .. stem .. '.heic', 'original')
  ok(exportPhotos({ st:photo('raw/A.CR3') }, out, {
    LR_collisionHandling = 'rename',
    LR_renamingTokensOn = true,
    LR_tokens = '{{custom_token}}',
    LR_tokenCustomString = stem,
  }))
  local expected = string.rep('猫', 82) .. '-2.heic'
  eq(exists(out .. '/' .. expected), 'file', 'no partial code point')
  eq(#listDir(out), 2, 'one new file')
end)

test('naming_digit_prefixed_stem_preserved', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/00042_x.CR3') }, out))
  eq(exists(out .. '/00042_x.heic'), 'file', 'digit stem kept')
end)

-- Cross-folder sourceFolder same-stem ----------------------------------------

test('source_folder_same_stem_tokens_off', function(st)
  local p1, p2 = st:photo('day1/IMG_0001.CR3'), st:photo('day2/IMG_0001.CR3')
  ok(exportPhotos({ p1, p2 }))
  eq(exists(st.testRoot .. '/day1/IMG_0001.heic'), 'file', 'day1')
  eq(exists(st.testRoot .. '/day2/IMG_0001.heic'), 'file', 'day2')
  eq(exists(st.testRoot .. '/day2/IMG_0001-2.heic'), nil, 'no -2')
  assertNoFailures(st)
end)

test('source_folder_same_stem_tokens_on', function(st)
  local p1, p2 = st:photo('day1/IMG_0001.CR3'), st:photo('day2/IMG_0001.CR3')
  ok(exportPhotos({ p1, p2 }, nil, {
    LR_renamingTokensOn = true,
    LR_tokens = '{{custom_token}}{{image_name}}',
    LR_tokenCustomString = 'v_',
  }))
  eq(exists(st.testRoot .. '/day1/v_IMG_0001.heic'), 'file', 'day1')
  eq(exists(st.testRoot .. '/day2/v_IMG_0001.heic'), 'file', 'day2')
end)

test('source_folder_same_stem_empty_tokens', function(st)
  local p1, p2 = st:photo('day1/IMG_0001.CR3'), st:photo('day2/IMG_0001.CR3')
  ok(exportPhotos({ p1, p2 }, nil, {
    LR_renamingTokensOn = true,
    LR_tokens = '{{custom_token}}',
    LR_tokenCustomString = '',
  }))
  local d1, d2 =
    listDir(st.testRoot .. '/day1'), listDir(st.testRoot .. '/day2')
  eq(#d1, 2, 'day1 entries')
  eq(#d2, 2, 'day2 entries')
  local function heic(list)
    for _, f in ipairs(list) do
      if f:find('%.heic$') then
        return f
      end
    end
  end
  eq(heic(d1), heic(d2), 'same intended name in both folders')
end)

-- Rendering profiles & CLI contract ------------------------------------------

local function renderOf(st, hdr)
  for _, t in ipairs(st.renderedTasks) do
    if (not not t.enableHDRDisplay) == hdr then
      return t
    end
  end
end

for cs, lr in pairs {
  SRGB = 'sRGB',
  DisplayP3 = 'DisplayP3',
  AdobeRGB1998 = 'AdobeRGB',
  Rec2020 = 'Rec2020',
} do
  test('sdr_color_space_' .. cs, function(st)
    local out = st:dir('out')
    ok(exportPhotos({ st:photo('raws/A.CR3') }, out, { HEICColorSpace = cs }))
    eq(#st.renderedTasks, 1, 'renders')
    local t = st.renderedTasks[1]
    eq(t.colorSpace, lr, 'lr color space')
    eq(t.bitDepth, 16, 'bit depth')
    check(not t.enableHDRDisplay, 'sdr render')
    local c = st.cliCalls[1]
    check(c.sdrFrom and not c.hdrFrom, 'sdr only flags')
  end)
end

for cs, lr in pairs {
  SRGB = 'sRGB_hdr',
  DisplayP3 = 'p3_hdr',
  Rec2020 = 'Rec2020_hdr',
  AdobeRGB1998 = 'sRGB_hdr',
} do
  test('hdr_only_color_space_' .. cs, function(st)
    local out = st:dir('out')
    ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
      HEICUseHDR = true,
      HEICHDRMode = 'hdrOnly',
      HEICColorSpace = cs,
    }))
    eq(#st.renderedTasks, 1, 'renders')
    eq(st.renderedTasks[1].colorSpace, lr, 'hdr color space')
    check(st.renderedTasks[1].enableHDRDisplay, 'hdr flag')
    local c = st.cliCalls[1]
    check(c.hdrFrom and not c.sdrFrom, 'hdr only flags')
  end)
end

test('adaptive_hdr_rec2020_pair', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    HEICUseHDR = true,
    HEICColorSpace = 'Rec2020',
  }))
  eq(renderOf(st, false).colorSpace, 'Rec2020', 'sdr')
  eq(renderOf(st, true).colorSpace, 'Rec2020_hdr', 'hdr')
  local c = st.cliCalls[1]
  check(c.sdrFrom and c.hdrFrom, 'both flags')
end)

test('adaptive_hdr_unknown_mode_normalized', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    HEICUseHDR = true,
    HEICHDRMode = 'bogus',
  }))
  local c = st.cliCalls[1]
  check(c.sdrFrom and c.hdrFrom, 'treated as sdrAndGain')
end)

test('adaptive_hdr_batch_uses_two_sessions', function(st)
  local out = st:dir('out')
  local photos = {}
  for i = 1, 6 do
    photos[i] = st:photo(string.format('d%d/IMG_%d.CR3', i, i))
  end
  ok(exportPhotos(photos, out, {
    HEICUseHDR = true,
    HEICColorSpace = 'DisplayP3',
    LR_size_doConstrain = true,
    LR_size_maxWidth = 32,
    LR_outputSharpeningOn = true,
  }))
  eq(#st.cliCalls, 6, 'cli calls')
  eq(#st.renderedTasks, 12, 'renders')
  check(sessionsUsed(st) <= 2, 'sessions used: %d', sessionsUsed(st))
  for _, t in ipairs(st.renderedTasks) do
    eq(t.sizeMaxWidth, 32, 'size copied')
    eq(t.outputSharpeningOn, true, 'sharpening copied')
  end
  for i = 1, 6 do
    eq(exists(string.format('%s/IMG_%d.heic', out, i)), 'file', 'out ' .. i)
  end
  assertTempClean(st)
end)

test('adaptive_hdr_pairs_match_photos', function(st)
  local out = st:dir('out')
  local photos =
    { st:photo('a/X.CR3'), st:photo('b/X.CR3'), st:photo('c/Y.CR3') }
  ok(exportPhotos(photos, out, { HEICUseHDR = true }, nil))
  local byPhoto = {}
  for _, t in ipairs(st.renderedTasks) do
    byPhoto[t.photoId] = (byPhoto[t.photoId] or 0) + 1
  end
  for _, p in ipairs(photos) do
    eq(byPhoto[p.id], 2, 'renders for photo ' .. p.id)
  end
  local seen = {}
  for _, c in ipairs(st.cliCalls) do
    check(not seen[c.hdrFrom], 'hdr input reused: %s', c.hdrFrom)
    seen[c.hdrFrom] = true
  end
end)

test(
  'adaptive_hdr_cancel_after_first_photo_stops_worker_before_cleanup',
  function(st)
    local progress = import 'AgProgress'
    local makeScope, parent = progress.makeScope, nil
    progress.makeScope = function(...)
      local scope = makeScope(...)
      if tostring(select(3, ...)):find('HEIC') then
        parent = scope
      end
      return scope
    end
    local aborted, dir, workerId, pending
    st.holdRender = function(task)
      if task.enableHDRDisplay and task.dstPath:match('hdr_00002%.tif$') then
        pending = true
        return true
      end
    end
    st.afterEncode = function(call)
      dir = import('LrPathUtils').parent(call.hdrFrom)
      for _, task in ipairs(st.renderedTasks) do
        if task.enableHDRDisplay then
          workerId = task.sessionId
        end
      end
      assert(parent):cancel()
    end
    st.onAbort = function(id)
      if id == workerId then
        aborted = exists(dir)
      end
    end
    local photos = {}
    for i = 1, 12 do
      photos[i] = st:photo('raw/P' .. i .. '.CR3')
    end
    local out = st:dir('out')
    local ran, err =
      import('LrTasks').pcall(exportPhotos, photos, out, { HEICUseHDR = true })
    progress.makeScope = makeScope
    assert(ran, err)
    eq(#st.cliCalls, 1, 'no further photos encoded')
    check(pending, 'second HDR rendition was still in flight')
    eq(readAll(out .. '/P1.heic'), 'MOCK_HEIC:10', 'first photo completed')
    eq(aborted, 'directory', 'worker aborted with its directory still present')
    eq(exists(dir), nil, 'worker directory removed')
    assertTempClean(st)
  end
)

test('filter_adaptive_hdr_resize_sharpen_watermark', function(st)
  local settings = {
    LR_format = 'JPEG',
    HEICUseHDR = true,
    LR_size_doConstrain = true,
    LR_size_maxWidth = 144,
    LR_outputSharpeningOn = true,
    LR_useWatermark = true,
    LR_watermarking_id = 'test-badge',
  }
  ok(
    exportPhotos(
      { st:photo('r/A.CR3') },
      st:dir('out'),
      settings,
      { useFilter = true }
    )
  )
  eq(#st.renderedTasks, 2, 'primary and alternate')
  for _, t in ipairs(st.renderedTasks) do
    eq(t.sizeDoConstrain, true, 'resize enabled')
    eq(t.sizeMaxWidth, 144, 'width')
    eq(t.outputSharpeningOn, true, 'sharpening')
    eq(t.watermarkingId, 'test-badge', 'watermark')
  end
  assertNoFailures(st)
end)

test('intermediates_path_is_file', function(st)
  local out = st:dir('out')
  local dir = out .. '/A.heic-intermediates'
  Mocks.writeText(dir, 'keep')
  ok(
    exportPhotos({ st:photo('r/A.CR3') }, out, { HEICKeepIntermediates = true })
  )
  assertFailureLike(st, 'Cannot overwrite a non%-file item:')
  eq(readAll(dir), 'keep', 'existing file untouched')
  assertTempClean(st)
end)

test('cli_quality_and_bit_depth', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    HEICQuality = 42,
    HEICBitDepth = 8,
  }))
  local c = st.cliCalls[1]
  check(close(c.quality, 0.42), 'quality %s', tostring(c.quality))
  eq(c.outputBitDepth, 8, 'bit depth')
  eq(c.verbose, true, 'verbose')
  check(c.sizeLimit == nil and c.minQuality == nil, 'no size-limit flags')
  eq(readAll(out .. '/A.heic'), 'MOCK_HEIC:8', 'output content')
end)

test('cli_size_limit', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    HEICUseSizeLimit = true,
    HEICSizeLimit = 1500,
    HEICMinQuality = 20,
    HEICMaxQuality = 80,
  }))
  local c = st.cliCalls[1]
  eq(c.sizeLimit, 1500000, 'size limit bytes')
  check(close(c.minQuality, 0.2), 'min quality')
  check(close(c.maxQuality, 0.8), 'max quality')
  eq(c.quality, nil, 'no quality')
  eq(c.outputBitDepth, 10, 'default bit depth')
end)

test('cli_paths_with_quotes', function(st)
  local out = st:dir("it's out")
  ok(exportPhotos({ st:photo("raws/it's.CR3") }, out))
  eq(exists(out .. "/it's.heic"), 'file', 'quoted path')
end)

-- Intermediates ---------------------------------------------------------------

test('keep_intermediates_adaptive', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    HEICUseHDR = true,
    HEICKeepIntermediates = true,
    sdkProperties_secret = 'x',
  }))
  local dir = out .. '/A.heic-intermediates'
  local files = table.concat(listDir(dir), ',')
  eq(
    files,
    'alternate-export-settings.txt,alternate-hdr.tif,encoder-output.log,'
      .. 'primary-export-settings.txt,primary.tif',
    'intermediate files'
  )
  local dump = readAll(dir .. '/primary-export-settings.txt')
  check(dump:find('HEICUseHDR = true', 1, true), 'heic keys dumped')
  check(dump:find('LR_format = "TIFF"', 1, true), 'LR keys dumped with %%q')
  for line in dump:gmatch('[^\n]+') do
    check(line:find('^LR_') or line:find('^HEIC'), 'leaked key: %s', line)
  end
  local c = st.cliCalls[1]
  eq(std(c.sdrFrom), std(dir .. '/primary.tif'), 'sdr from kept file')
  eq(std(c.hdrFrom), std(dir .. '/alternate-hdr.tif'), 'hdr from kept')
  assertTempClean(st)
end)

test('keep_intermediates_hdr_only_and_stale_dir', function(st)
  local out = st:dir('out')
  local dir = out .. '/A.heic-intermediates'
  Mocks.writeText(
    dir .. '/alternate-hdr.tif',
    'obsolete alternate from prior export'
  )
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    HEICUseHDR = true,
    HEICHDRMode = 'hdrOnly',
    HEICKeepIntermediates = true,
  }))
  eq(
    table.concat(listDir(dir), ','),
    'encoder-output.log,primary-export-settings.txt,primary.tif',
    'hdrOnly intermediates'
  )
  eq(std(st.cliCalls[1].hdrFrom), std(dir .. '/primary.tif'), 'hdr primary')
end)

test('keep_intermediates_symlinked_output', function(st)
  local real = st:dir('real')
  local link = st.testRoot .. '/link'
  os.execute(string.format('ln -s %s %s', sq(real), sq(link)))
  ok(exportPhotos({ st:photo('raws/A.CR3') }, link, {
    HEICKeepIntermediates = true,
  }))
  eq(exists(real .. '/A.heic'), 'file', 'output through symlink')
  eq(exists(real .. '/A.heic-intermediates/primary.tif'), 'file', 'kept tif')
end)

test('temp_cleanup_on_encoder_failure', function(st)
  st.mockEncoderExitCode = 3 * 256
  st.mockEncoderOutput = function(cmd)
    return 'verbose: '
      .. cmd
      .. '\nError: boom: bad input '
      .. assert(cmd:match("%-%-sdr%-from '([^']+)'"))
      .. '\n'
  end
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3'), st:photo('b/B.CR3') }, out, {
    HEICUseHDR = true,
  }))
  local m = assertFailureLike(st, 'exit code 3')
  eq(#failures(st), 1, 'both failures grouped under one reason')
  check(
    m:find('boom: bad input <primary>', 1, true)
      and not m:find(st.testRoot, 1, true),
    'stable diagnostic: %s',
    m
  )
  eq(#listDir(out), 0, 'no outputs')
  assertTempClean(st)
end)

test('render_failure_reported_and_rest_continue', function(st)
  local out = st:dir('out')
  local bad = st:photo('a/BAD.CR3', 'render exploded')
  local good = st:photo('b/GOOD.CR3')
  ok(exportPhotos({ bad, good }, out, { HEICUseHDR = true }))
  eq(exists(out .. '/GOOD.heic'), 'file', 'good exported')
  eq(exists(out .. '/BAD.heic'), nil, 'bad not exported')
  local _, n = failures(st)
  eq(n, 1, 'error dialog shown once')
  assertTempClean(st)
end)

-- Catalog reimport ------------------------------------------------------------

test('reimport_stack_above', function(st)
  local p1 = st:photo('day1/IMG.CR3')
  ok(exportPhotos({ p1 }, nil, {
    LR_reimportExportedPhoto = true,
    LR_reimport_stackWithOriginal = true,
    LR_reimport_stackWithOriginal_position = 'above',
  }))
  eq(#st.addedCatalogPhotos, 1, 'added')
  local a = st.addedCatalogPhotos[1]
  eq(std(a.path), std(st.testRoot .. '/day1/IMG.heic'), 'added path')
  eq(a.stackPhotoId, p1.id, 'stacked with source')
  eq(a.position, 'above', 'position')
end)

test('reimport_stack_below_default', function(st)
  local p1 = st:photo('day1/IMG.CR3')
  ok(exportPhotos({ p1 }, nil, {
    LR_reimportExportedPhoto = true,
    LR_reimport_stackWithOriginal = true,
  }))
  eq(st.addedCatalogPhotos[1].position, 'below', 'position')
end)

test('reimport_unstacked', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    LR_reimportExportedPhoto = true,
    LR_reimport_stackWithOriginal = false,
  }))
  local a = st.addedCatalogPhotos[1]
  check(a and a.stackWith == nil and a.position == nil, 'unstacked add')
end)

test('reimport_idempotent_overwrite', function(st)
  local out = st:dir('out')
  local p = st:photo('raws/A.CR3')
  local s = {
    LR_reimportExportedPhoto = true,
    LR_collisionHandling = 'overwrite',
  }
  ok(exportPhotos({ p }, out, s))
  ok(exportPhotos({ p }, out, s))
  eq(#st.addedCatalogPhotos, 1, 'added once')
  eq(#st.cliCalls, 2, 'encoded twice')
end)

test('reimport_disabled_adds_nothing', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out))
  eq(#st.addedCatalogPhotos, 0, 'nothing added')
end)

test('reimport_failure_reported', function(st)
  st.failAddPhotoError = 'catalog locked'
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('raws/A.CR3') }, out, {
    LR_reimportExportedPhoto = true,
  }))
  assertFailureLike(st, 'catalog locked')
  eq(exists(out .. '/A.heic'), 'file', 'file still written')
end)

-- Collisions ------------------------------------------------------------------

test('collision_ask_once_rename', function(st)
  local out = st:dir('out')
  Mocks.writeText(out .. '/A.heic', 'old')
  Mocks.writeText(out .. '/B.heic', 'old')
  st.nextCollisionChoice = 'rename'
  ok(exportPhotos({ st:photo('a/A.CR3'), st:photo('b/B.CR3') }, out, {
    LR_collisionHandling = 'ask',
  }))
  eq(#st.collisionDialogCalls, 1, 'dialog once')
  local texts = table.concat(st.collisionDialogCalls[1].staticTexts, '\n')
  check(
    texts:find(std(out) .. '/A.heic\n' .. std(out) .. '/B.heic', 1, true),
    'sorted collisions: %s',
    texts
  )
  eq(exists(out .. '/A-2.heic'), 'file', 'A renamed')
  eq(exists(out .. '/B-2.heic'), 'file', 'B renamed')
  eq(readAll(out .. '/A.heic'), 'old', 'A untouched')
end)

test('collision_ask_overwrite', function(st)
  local out = st:dir('out')
  Mocks.writeText(out .. '/A.heic', 'old')
  st.nextCollisionChoice = 'overwrite'
  ok(exportPhotos({ st:photo('a/A.CR3') }, out))
  check(readAll(out .. '/A.heic') ~= 'old', 'overwritten')
end)

test('collision_ask_skip_does_not_render', function(st)
  local out = st:dir('out')
  Mocks.writeText(out .. '/A.heic', 'old')
  st.nextCollisionChoice = 'skip'
  ok(exportPhotos({ st:photo('a/A.CR3'), st:photo('b/B.CR3') }, out))
  eq(readAll(out .. '/A.heic'), 'old', 'kept')
  eq(#st.renderedTasks, 1, 'only B rendered')
  eq(exists(out .. '/B.heic'), 'file', 'B exported')
end)

test('collision_ask_cancel_aborts_all', function(st)
  local out = st:dir('out')
  Mocks.writeText(out .. '/A.heic', 'old')
  st.nextCollisionChoice = 'cancel'
  exportPhotos({ st:photo('a/A.CR3'), st:photo('b/B.CR3') }, out)
  eq(#st.renderedTasks, 0, 'no renders')
  eq(exists(out .. '/B.heic'), nil, 'nothing written')
  assertTempClean(st)
end)

test('collision_ask_no_existing_no_dialog', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3') }, out))
  eq(#st.collisionDialogCalls, 0, 'no dialog')
end)

test('collision_multiple_export_and_unknown_prompt', function(st)
  local out = st:dir('out')
  Mocks.writeText(out .. '/A.heic', 'old')
  st.nextCollisionChoice = 'rename'
  for _, policy in ipairs { 'multipleExport', 'weird' } do
    ok(exportPhotos({ st:photo('a/A.CR3') }, out, {
      LR_collisionHandling = policy,
    }))
  end
  eq(#st.collisionDialogCalls, 2, 'dialog per export')
  eq(exists(out .. '/A-3.heic'), 'file', 'second rename sees first')
end)

test('collision_overwrite_policy', function(st)
  local out = st:dir('out')
  Mocks.writeText(out .. '/A.heic', 'old')
  ok(exportPhotos({ st:photo('a/A.CR3') }, out, {
    LR_collisionHandling = 'overwrite',
  }))
  check(readAll(out .. '/A.heic') ~= 'old', 'overwritten')
  eq(#st.collisionDialogCalls, 0, 'no dialog')
end)

test('collision_case_insensitive_intra_batch_skip', function(st)
  local out = st:dir('out')
  local p1, p2 = st:photo('a/img_0001.CR3'), st:photo('b/IMG_0001.CR3')
  ok(exportPhotos({ p1, p2 }, out, { LR_collisionHandling = 'skip' }))
  eq(
    #st.renderedTasks,
    2,
    'skip considers disk after allocating distinct names'
  )
  eq(
    table.concat(listDir(out), ','),
    'IMG_0001-2.heic,img_0001.heic',
    'both exported'
  )
end)

test('collision_case_insensitive_intra_batch_rename', function(st)
  local out = st:dir('out')
  local p1, p2 = st:photo('a/img_0001.CR3'), st:photo('b/IMG_0001.CR3')
  ok(exportPhotos({ p1, p2 }, out, { LR_collisionHandling = 'rename' }))
  eq(table.concat(listDir(out), ','), 'IMG_0001-2.heic,img_0001.heic', 'names')
end)

test('collision_intra_batch_overwrite_does_not_clobber', function(st)
  local out = st:dir('out')
  local p1, p2 = st:photo('a/IMG.CR3'), st:photo('b/IMG.CR3')
  ok(exportPhotos({ p1, p2 }, out, { LR_collisionHandling = 'overwrite' }))
  eq(table.concat(listDir(out), ','), 'IMG-2.heic,IMG.heic', 'both kept')
end)

test('collision_sequential_rename_respects_claims', function(st)
  local out = st:dir('out')
  Mocks.writeText(out .. '/IMG.heic', 'old')
  local p1, p2 = st:photo('a/IMG.CR3'), st:photo('b/IMG-2.CR3')
  ok(exportPhotos({ p1, p2 }, out, { LR_collisionHandling = 'rename' }))
  eq(
    table.concat(listDir(out), ','),
    'IMG-2-2.heic,IMG-2.heic,IMG.heic',
    'unique names'
  )
  eq(readAll(out .. '/IMG.heic'), 'old', 'existing untouched')
end)

test('collision_date_like_stem_rename', function(st)
  local out = st:dir('out')
  Mocks.writeText(out .. '/2026-12-29.heic', 'old')
  ok(exportPhotos({ st:photo('a/2026-12-29.CR3') }, out, {
    LR_collisionHandling = 'rename',
  }))
  eq(exists(out .. '/2026-12-29-2.heic'), 'file', 'suffix appended')
  eq(exists(out .. '/2026-12-30.heic'), nil, 'date not bumped')
end)

test('collision_symlinked_dir_identity', function(st)
  local real = st:dir('real')
  local link = st.testRoot .. '/link'
  os.execute(string.format('ln -s %s %s', sq(real), sq(link)))
  Mocks.writeText(real .. '/A.heic', 'old')
  ok(exportPhotos({ st:photo('a/A.CR3') }, link, {
    LR_collisionHandling = 'skip',
  }))
  eq(readAll(real .. '/A.heic'), 'old', 'skipped via symlink')
  eq(#st.renderedTasks, 0, 'not rendered')
end)

test('collision_directory_at_output_path', function(st)
  local out = st:dir('out')
  st:dir('out/A.heic')
  ok(exportPhotos({ st:photo('a/A.CR3'), st:photo('b/B.CR3') }, out, {
    LR_collisionHandling = 'overwrite',
  }))
  assertFailureLike(st, 'non%-file')
  eq(exists(out .. '/A.heic'), 'directory', 'directory kept')
  eq(exists(out .. '/B.heic'), 'file', 'rest exported')
end)

test('collision_source_heic_ask_disables_overwrite', function(st)
  local p = st:photo('day1/IMG_0001.HEIC')
  local before = readAll(p.path)
  st.nextCollisionChoice = 'overwrite'
  ok(exportPhotos({ p }, nil, { LR_extensionCase = 'uppercase' }))
  eq(#st.collisionDialogCalls, 1, 'dialog shown')
  local over
  for _, b in ipairs(st.collisionDialogCalls[1].pushButtons) do
    if b.title:lower():find('overwrite') then
      over = b
    end
  end
  check(over and over.enabled == false, 'overwrite disabled')
  eq(readAll(p.path), before, 'source untouched')
end)

test('collision_source_heic_overwrite_refused', function(st)
  local p = st:photo('day1/IMG_0001.HEIC')
  local before = readAll(p.path)
  ok(exportPhotos({ p }, nil, { LR_collisionHandling = 'overwrite' }))
  eq(readAll(p.path), before, 'source untouched')
  assertFailureLike(st, 'source photo')
  eq(#st.cliCalls, 0, 'not encoded')
end)

test('collision_source_heic_rename', function(st)
  local p = st:photo('day1/IMG_0001.HEIC')
  ok(exportPhotos({ p }, nil, {
    LR_collisionHandling = 'rename',
    LR_extensionCase = 'uppercase',
  }))
  eq(exists(st.testRoot .. '/day1/IMG_0001-2.HEIC'), 'file', 'renamed')
end)

test('collision_source_heic_skip', function(st)
  local p = st:photo('day1/IMG_0001.HEIC')
  ok(exportPhotos({ p }, nil, { LR_collisionHandling = 'skip' }))
  eq(#st.renderedTasks, 0, 'skipped')
  assertNoFailures(st)
end)

-- Dialog observers & settings ------------------------------------------------

local function openDialog(sdk, opts)
  local internal, relay = makeSettings(sdk, opts)
  local provider = (opts and opts.useFilter and not opts.alsoUseService)
      and heicFilter
    or heicService
  provider:startDialog(internal)
  return internal, relay, provider
end

test('dialog_hdr_clamps_adobe_rgb', function(_)
  local internal, r = openDialog { HEICColorSpace = 'AdobeRGB1998' }
  eq(r.HEICColorSpace, 'AdobeRGB1998', 'sdr keeps adobe')
  r.HEICUseHDR = true
  eq(r.HEICColorSpace, 'SRGB', 'hdr clamps')
  r.HEICColorSpace = 'AdobeRGB1998'
  eq(r.HEICColorSpace, 'SRGB', 'cannot pick adobe in hdr')
  heicService:endDialog(internal, 'ok')
end)

test('dialog_unknown_color_space_on_start', function(_)
  local internal, r = openDialog { HEICColorSpace = 'ProPhoto' }
  eq(r.HEICColorSpace, 'SRGB', 'normalized on start')
  heicService:endDialog(internal, 'ok')
end)

test('dialog_hdr_start_with_adobe', function(_)
  local internal, r =
    openDialog { HEICColorSpace = 'AdobeRGB1998', HEICUseHDR = true }
  eq(r.HEICColorSpace, 'SRGB', 'normalized on start')
  heicService:endDialog(internal, 'ok')
end)

test('dialog_min_max_quality_clamp', function(_)
  local internal, r = openDialog {}
  r.HEICMinQuality = 95
  eq(r.HEICMaxQuality, 95, 'max follows min')
  r.HEICMaxQuality = 5
  eq(r.HEICMinQuality, 5, 'min follows max')
  heicService:endDialog(internal, 'ok')
end)

test('dialog_service_filter_mutual_exclusion', function(_)
  local internal, r = openDialog(
    {},
    { useFilter = true, alsoUseService = true }
  )
  check(r.LR_cantExportBecause, 'cant export while both active')
  heicFilter:sectionForFilterInDialog(internal)
  check(
    table.concat(Mocks.lastStaticTexts):find('Remove the Export HEIC'),
    'warning constructed'
  )
  internal.exportFilters = nil
  eq(r.LR_cantExportBecause, nil, 'cleared after removal')
  internal.exportFilters = { heicFilter }
  check(r.LR_cantExportBecause, 'set again')
  heicService:endDialog(internal, 'ok')
  eq(r.LR_cantExportBecause, nil, 'cleared on endDialog')
  Mocks.lastStaticTexts = {}
  heicFilter:sectionForFilterInDialog(internal)
  check(
    not table.concat(Mocks.lastStaticTexts):find('Remove the Export HEIC'),
    'normal filter omits warning'
  )
  internal.exportFilters = { heicFilter }
  eq(r.LR_cantExportBecause, nil, 'closed service observer stays detached')
end)

test('dialog_sections_build', function(_)
  local internal = openDialog {}
  local top = heicService:sectionsForTopOfDialog(internal)
  local bottom = heicService:sectionsForBottomOfDialog(internal)
  check(type(top) == 'table' and top[1].title, 'top section')
  check(type(bottom) == 'table' and bottom[1].title, 'bottom section')
  check(not heicService:pluginIsBroken(), 'plugin healthy')
  heicService:endDialog(internal, 'ok')
  local fInternal = openDialog({}, { useFilter = true })
  local fs = heicFilter:sectionForFilterInDialog(fInternal)
  check(type(fs) == 'table' and fs.title, 'filter section')
  check(not heicFilter:pluginIsBroken(), 'filter healthy')
end)

test('dialog_done_does_not_mutate_lr_settings', function(_)
  local internal = openDialog {
    LR_export_destinationType = 'desktop',
    LR_collisionHandling = 'ask',
    LR_reimportExportedPhoto = true,
    LR_format = 'JPEG',
  }
  heicService:updateExportSettings(internal)
  eq(internal.export_destinationType, 'desktop', 'destination kept')
  eq(internal.collisionHandling, 'ask', 'collision kept')
  eq(internal.reimportExportedPhoto, true, 'reimport kept')
  eq(internal.tiff_compressionMethod, nil, 'compression untouched')
  import('AgExportSettings').copyTableToPrefs { paramsTable = internal }
  eq(
    Mocks.preferences.user.AgExport_format,
    'JPEG',
    'Done preserves format in prefs'
  )
  heicService:endDialog(internal, 'ok')
end)

test('runtime_service_and_filter_preset_errors', function(st)
  local out = st:dir('out')
  local res = exportPhotos(
    { st:photo('a/A.CR3') },
    out,
    nil,
    { useFilter = true, alsoUseService = true }
  )
  check(not res.ok, 'export must raise an error')
  check(res.err:find('post%-process action'), 'message: %s', res.err)
  eq(#st.renderedTasks, 0, 'nothing rendered')
  eq(#st.cliCalls, 0, 'nothing encoded')
end)

-- Filter provider ---------------------------------------------------------------

test('filter_writes_heic_into_jpg_path', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3') }, out, {
    LR_format = 'JPEG',
    HEICBitDepth = 8,
  }, { useFilter = true }))
  eq(readAll(out .. '/A.jpg'), 'MOCK_HEIC:8', 'heic bytes in jpg path')
  assertNoFailures(st)
  assertTempClean(st)
end)

test('filter_adaptive_hdr_batch_continue_past_failure', function(st)
  local out = st:dir('out')
  local photos = {
    st:photo('a/A.CR3'),
    st:photo('b/BAD.CR3', 'render exploded'),
    st:photo('c/C.CR3'),
  }
  ok(exportPhotos(photos, out, {
    LR_format = 'JPEG',
    HEICUseHDR = true,
  }, { useFilter = true }))
  eq(exists(out .. '/A.jpg'), 'file', 'A')
  eq(exists(out .. '/C.jpg'), 'file', 'C after failure')
  eq(exists(out .. '/BAD.jpg'), nil, 'BAD missing')
  eq(#st.cliCalls, 2, 'encoded two')
  for _, c in ipairs(st.cliCalls) do
    check(c.sdrFrom and c.hdrFrom, 'adaptive flags')
  end
  local _, n = failures(st)
  eq(n, 1, 'failure reported')
  assertTempClean(st)
end)

test('filter_encoder_failure_continues', function(st)
  st.mockEncoderExitCode = function(cmd)
    return cmd:find('/A.jpg', 1, true) and 256
  end
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3'), st:photo('b/B.CR3') }, out, {
    LR_format = 'JPEG',
  }, { useFilter = true }))
  assertFailureLike(st, 'exit code 1')
  eq(exists(out .. '/B.jpg'), 'file', 'encoded after first failure')
  assertTempClean(st)
end)

test('filter_keep_intermediates', function(st)
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3') }, out, {
    LR_format = 'JPEG',
    HEICUseHDR = true,
    HEICKeepIntermediates = true,
  }, { useFilter = true }))
  local dir = out .. '/A.jpg-intermediates'
  eq(
    table.concat(listDir(dir), ','),
    'alternate-export-settings.txt,alternate-hdr.tif,encoder-output.log,'
      .. 'primary-export-settings.txt,primary.tif',
    'filter intermediates'
  )
end)

-- Real encoder bridge -------------------------------------------------------------

test('bridge_sdr_8bit_p3', function(st)
  st.realCli = true
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3') }, out, {
    HEICBitDepth = 8,
    HEICColorSpace = 'DisplayP3',
  }))
  local info = inspect(out .. '/A.heic')
  check(info.exists and info.uti == 'public.heic', 'heic')
  eq(info.bitDepth, 8, 'bit depth')
  check(not info.hasISOGainMap, 'no gain map')
end, true)

test('bridge_hdr_only_rec2020', function(st)
  st.realCli = true
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3') }, out, {
    HEICUseHDR = true,
    HEICHDRMode = 'hdrOnly',
    HEICColorSpace = 'Rec2020',
  }))
  local info = inspect(out .. '/A.heic')
  check(info.exists and info.bitDepth == 10, 'hdr heic')
  check(not info.hasISOGainMap, 'no gain map')
end, true)

test('bridge_size_limit_batch_adaptive', function(st)
  st.realCli = true
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/X.CR3'), st:photo('b/X.CR3') }, out, {
    HEICUseHDR = true,
    HEICUseSizeLimit = true,
    HEICSizeLimit = 50,
  }))
  for _, n in ipairs { 'X.heic', 'X-2.heic' } do
    local info = inspect(out .. '/' .. n)
    check(info.exists and info.hasISOGainMap, n)
    check(info.fileSize <= 50000, '%s size %d', n, info.fileSize)
  end
  assertTempClean(st)
end, true)

test('bridge_filter_real_cli', function(st)
  st.realCli = true
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3') }, out, {
    LR_format = 'JPEG',
    HEICUseHDR = true,
  }, { useFilter = true }))
  local info = inspect(out .. '/A.jpg')
  check(info.uti == 'public.heic' and info.hasISOGainMap, 'heic in jpg')
end, true)

-- Expected outputs for two identical logical names. Rows describe disk
-- contents before export; values are the sequence numbers actually encoded.
local diskMatrix = {
  { disk = {}, rename = { 1, 2 }, skip = { 1, 2 } },
  { disk = { 1 }, rename = { 2, 3 }, skip = { 2 } },
  { disk = { 2 }, rename = { 1, 3 }, skip = { 1 } },
  { disk = { 1, 2 }, rename = { 3, 4 }, skip = {} },
}
for i, row in ipairs(diskMatrix) do
  for _, mode in ipairs {
    'overwrite',
    'rename',
    'skip',
    'ask-overwrite',
    'ask-rename',
    'ask-skip',
    'multipleExport',
  } do
    test('collision_matrix_' .. i .. '_' .. mode, function(st)
      local out = st:dir('out')
      local function path(n)
        return out .. (n == 1 and '/P1.heic' or '/P1-' .. n .. '.heic')
      end
      for _, n in ipairs(row.disk) do
        Mocks.writeText(path(n), 'existing')
      end
      local choice = mode:match('^ask%-(.*)')
        or (mode == 'multipleExport' and 'rename')
      st.nextCollisionChoice = choice
      ok(
        exportPhotos(
          { st:photo('a/P1.CR3'), st:photo('b/P1.CR3') },
          out,
          { LR_collisionHandling = mode:match('^ask') and 'ask' or mode }
        )
      )
      local expected = row[choice or mode] or { 1, 2 }
      eq(
        #st.collisionDialogCalls,
        choice and #row.disk > 0 and 1 or 0,
        'preflight prompts'
      )
      eq(#st.cliCalls, #expected, 'encoded count')
      eq(#st.renderedTasks, #expected, 'skipped before render')
      for j, n in ipairs(expected) do
        eq(std(st.cliCalls[j].outputPath), std(path(n)), 'allocated name')
      end
      for _, n in ipairs(row.disk) do
        if (choice or mode) ~= 'overwrite' then
          eq(readAll(path(n)), 'existing', 'preserved')
        end
      end
      assertNoFailures(st)
    end)
  end
end

for _, policy in ipairs {
  'rename',
  'skip',
  'ask-rename',
  'ask-skip',
  'ask-cancel',
} do
  test('collision_directory_' .. policy, function(st)
    local out = st:dir('out')
    st:dir('out/A.heic')
    local choice = policy:match('^ask%-(.*)')
    st.nextCollisionChoice = choice
    local result = exportPhotos(
      { st:photo('a/A.CR3') },
      out,
      { LR_collisionHandling = choice and 'ask' or policy }
    )
    if choice == 'cancel' then
      check(result.wasCanceled, 'canceled before render')
    else
      ok(result)
    end
    eq(#st.collisionDialogCalls, choice and 1 or 0, 'directory preflight')
    if choice then
      local dialog = st.collisionDialogCalls[1]
      check(
        table.concat(dialog.staticTexts):find('A%.heic'),
        'directory listed'
      )
      local overwrite
      for _, b in ipairs(dialog.pushButtons) do
        if b.title == 'Overwrite' then
          overwrite = b
        end
      end
      eq(assert(overwrite).enabled, false, 'refuse overwrite')
    end
    eq(
      exists(out .. '/A-2.heic'),
      (choice or policy) == 'rename' and 'file' or nil,
      'unique or skipped'
    )
    eq(exists(out .. '/A.heic'), 'directory', 'directory preserved')
    assertNoFailures(st)
  end)
end

for _, policy in ipairs { 'overwrite', 'ask' } do
  test('protect_another_input_at_generated_suffix_' .. policy, function(st)
    local out = st:dir('originals')
    local source = st:photo('originals/P1-2.HEIC')
    local before = readAll(source.path)
    local link = st.testRoot .. '/link'
    assert(os.execute('ln -s ' .. sq(out) .. ' ' .. sq(link)) == 0)
    st.nextCollisionChoice = 'cancel'
    local result = exportPhotos(
      { st:photo('a/P1.CR3'), st:photo('b/P1.CR3'), source },
      link,
      {
        LR_collisionHandling = policy,
        LR_renamingTokensOn = true,
        LR_tokens = 'P1',
        HEICUseHDR = true,
      }
    )
    eq(readAll(source.path), before, 'source at suffix kept intact')
    if policy == 'overwrite' then
      ok(result)
      eq(#st.renderedTasks, 4, 'two unprotected photos, two renders each')
      assertFailureLike(st, 'source photo')
    else
      check(result.wasCanceled, 'canceled via modal')
      eq(#st.renderedTasks, 0, 'cancel before primary or worker starts')
      local dialog = st.collisionDialogCalls[1]
      check(
        table.concat(dialog.staticTexts):find('P1%-2%.heic'),
        'lists preallocated suffix'
      )
      for _, b in ipairs(dialog.pushButtons) do
        if b.title == 'Overwrite' then
          eq(b.enabled, false, 'disabled')
        end
      end
    end
  end)
end

for _, serviceFirst in ipairs { true, false } do
  test('dialog_detach_' .. (serviceFirst and 'service' or 'filter'), function()
    local internal, p = makeSettings(
      {},
      { alsoUseService = true, useFilter = true }
    )
    heicFilter:startDialog(internal)
    heicService:startDialog(internal)
    local first, last =
      serviceFirst and heicService or heicFilter,
      serviceFirst and heicFilter or heicService
    first:endDialog(
      internal,
      serviceFirst and 'changedServiceProvider' or 'removedFilter'
    )
    p.HEICColorSpace = 'AdobeRGB1998'
    p.HEICUseHDR = true
    eq(p.HEICColorSpace, 'SRGB', 'surviving color clamp')
    p.HEICMaxQuality = 2
    eq(p.HEICMinQuality, 2, 'surviving quality clamp')
    last:endDialog(internal, 'ok')
    p.HEICColorSpace = 'AdobeRGB1998'
    eq(p.HEICColorSpace, 'AdobeRGB1998', 'no remaining clamps')
  end)
end

test('session_normalizes_locally_and_redirect_is_idempotent', function(st)
  local preset = {
    LR_renamingTokensOn = true,
    LR_tokens = 'custom',
    HEICUseHDR = true,
    HEICColorSpace = 'AdobeRGB1998',
    HEICHDRMode = 'unknown',
  }
  local internal, p = makeSettings(preset)
  heicService:updateExportSettings(internal)
  local tokens = p.LR_tokens
  heicService:updateExportSettings(internal)
  eq(p.LR_tokens, tokens, 'one prefix only')
  eq(p.HEICColorSpace, 'AdobeRGB1998', 'preset color untouched')
  eq(p.HEICHDRMode, 'unknown', 'preset mode untouched')
  local res = ok(exportPhotos({ st:photo('a/A.CR3') }, st:dir('out'), preset))
  eq(res.heicRelay.HEICColorSpace, 'AdobeRGB1998', 'encode leaves color intact')
  eq(res.heicRelay.HEICHDRMode, 'unknown', 'encode leaves mode intact')
  eq(renderOf(st, false).colorSpace, 'sRGB', 'normalized SDR')
  eq(renderOf(st, true).colorSpace, 'sRGB_hdr', 'normalized HDR')
end)

test('bridge_compare_and_extract_layers', function(st)
  st.realCli = true
  local out = st:dir('out')
  ok(exportPhotos({ st:photo('a/A.CR3') }, out, { HEICUseHDR = true }))
  local path = sq(out .. '/A.heic')
  local pipe = assert(
    io.popen(
      sq(cfg.toolBin)
        .. ' compare --json --rendition both '
        .. path
        .. ' '
        .. path
    )
  )
  local report = JSON.decode(pipe:read('*a'))
  pipe:close()
  eq(#report.comparisons, 2, 'compares both renditions')
  for _, metric in ipairs(report.comparisons) do
    eq(metric.normalizedRMSE, 0, 'identical images')
  end
  local dir = out .. '/layers'
  eq(
    os.execute(
      sq(cfg.toolBin) .. ' extract --output-dir ' .. sq(dir) .. ' ' .. path
    ),
    0,
    'extract exit'
  )
  for _, layer in ipairs { 'primary-sdr.png', 'gain-map.png', 'hdr-pq.png' } do
    local info = inspect(dir .. '/' .. layer)
    eq(info.uti, 'public.png', layer)
    check(info.width > 0 and info.height > 0, 'decoded %s', layer)
  end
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
