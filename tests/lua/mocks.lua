-- Boundary mocks below Export.lrmodule for Lightroom Lua plugin tests.
local Mocks, state = {}, nil
local function lower(s)
  return string.lower(tostring(s or ''))
end
local function noop() end
local function const(v)
  return function()
    return v
  end
end
local function idFn(x)
  return x
end
local function sq(v)
  return "'" .. tostring(v):gsub("'", "'\"'\"'") .. "'"
end
local function unquoteShell(s)
  return (s:gsub("'\"'\"'", '\1'):gsub("'", ''):gsub('\1', "'"))
end
local function injectAfterFirstArg(cmd, extra)
  local i, n = 1, #cmd
  while i <= n do
    if cmd:sub(i, i) == "'" then
      i = assert(cmd:find("'", i + 1, true), 'unclosed quote') + 1
    elseif cmd:sub(i, i + 2) == '"\'"' then
      i = i + 3
    elseif cmd:sub(i, i):match('%s') then
      return cmd:sub(1, i - 1) .. ' ' .. extra .. cmd:sub(i)
    else
      i = i + 1
    end
  end
  return cmd .. ' ' .. extra
end

function Mocks.install(hostConfig)
  local jsonRel =
    '/Contents/Frameworks/AgKernel.framework/Resources/JSON20100507.lua'
  local JSON = assert(loadfile(hostConfig.lrcApp .. jsonRel))()
  package.preload['rapidjson'] =
    const { encode = const '{}', decode = const {} }
  export('AgImageMetadataIOUtils') { traceLogger = const(noop) }

  local Obs = import 'AgObservations'
  local PU, FU = import 'AgPathUtils', import 'AgFileUtils'
  local LrFU = import 'LrFileUtils'
  local AgEventLoop = import 'AgEventLoop'
  local join = PU.stringByAppendingPathComponent
  local parent = PU.stringByDeletingLastPathComponent
  local extOf = PU.pathExtension

  local function ensureDir(d)
    local _ = FU.exists(d) ~= 'directory' and FU.ensureDirectoryExists(d)
    return d
  end
  local function writeText(p, txt)
    ensureDir(parent(p))
    local f = assert(io.open(p, 'wb'))
    f:write(txt)
    f:close()
  end
  Mocks.ensureDir, Mocks.writeText = ensureDir, writeText

  local uP = Obs.makeTable()
  local prefs =
    { user = uP, startup = Obs.makeTable(), system = Obs.makeTable() }
  prefs.synchronize, prefs.reloadPreferences = noop, noop
  prefs.getPreferenceFilePath = const(hostConfig.workDir .. '/prefs.agprefs')
  prefs.resetPreferences = function()
    local ks = {}
    for k in Obs.pairs(uP) do
      ks[#ks + 1] = k
    end
    for _, k in ipairs(ks) do
      uP[k] = nil
    end
  end
  Mocks.preferences = prefs
  export('AgPreferences')(prefs)

  local rawStd = PU.getStandardFilePath
  PU.getStandardFilePath = function(w)
    local isG = w == 'appData' or w == 'temp'
    local d = (state and state.standardDirs[w])
      or (isG and (hostConfig.workDir .. '/g-' .. w))
    return d and ensureDir(d) or rawStd(w)
  end
  import('LrPathUtils').getStandardFilePath = PU.getStandardFilePath
  local lg = setmetatable(
    { quick = const(noop), quickf = const(noop) },
    { __index = const(noop) }
  )
  export('LrLogger')(const(lg))

  local rawPulse = AgEventLoop.onPulse
  AgEventLoop.onPulse = function(dt, cb, ...)
    return rawPulse(
      (type(dt) == 'number' and dt > 0.01) and 0.005 or dt,
      cb,
      ...
    )
  end

  local LrTasks = import 'LrTasks'
  local rawExec = LrTasks.execute
  LrTasks.execute = function(cmd)
    local cmdStr = tostring(cmd)
    if
      not state
      or state.realCli
      or not cmdStr:find('ConvertToHeic', 1, true)
    then
      return rawExec(cmd)
    end
    local code = state.mockEncoderExitCode
    if type(code) == 'function' then
      code = code(cmdStr)
    end
    if code and code ~= 0 then
      local rawLog = cmdStr:match('%s>%s+(.+)%s+2>&1%s*$')
      if rawLog then
        local text = state.mockEncoderOutput
        if type(text) == 'function' then
          text = text(cmdStr)
        end
        writeText(unquoteShell(rawLog), text or 'Mock error\n')
      end
      return code
    end
    state.dumpSeq = (state.dumpSeq or 0) + 1
    local dumpPath = state.testRoot .. '/dump-' .. state.dumpSeq .. '.json'
    local injected =
      injectAfterFirstArg(cmdStr, '--dump-options ' .. sq(dumpPath))
    local rc = rawExec(injected)
    if rc ~= 0 then
      local _ = FU.exists(dumpPath) and FU.delete(dumpPath)
      return rc
    end
    local call = JSON.decode(assert(LrFU.readFile(dumpPath)))
    FU.delete(dumpPath)
    state.cliCalls[#state.cliCalls + 1] = call
    writeText(
      assert(call.outputPath),
      'MOCK_HEIC:' .. tostring(call.outputBitDepth)
    )
    if state.afterEncode then
      state.afterEncode(call)
    end
    return 0
  end

  local noopMod = setmetatable({}, { __index = const(noop) })
  local nMods = 'AgApplication AgAnalytics AgCommand AgEditExternally '
    .. 'AgImport AgLibraryThumbnailBuilder AgPreviewStrategies '
    .. 'AgRegionMetadata AgWatermarking AgWatermarkingThreaded'
  for m in nMods:gmatch('%S+') do
    export(m)(noopMod)
  end
  local falseMt = { __index = const(const(false)) }
  local falseMod = setmetatable({ burnFiles = noop }, falseMt)
  for m in
    ('AgLicenseInfo AgDiscBurning AgImageCommands AgVideoFileSupport VideoFeatures'):gmatch(
      '%S+'
    )
  do
    export(m)(falseMod)
  end

  export('AgSystemLimits') { concurrentExportBatchSize = const(4) }
  export('AgMinimizedMetadata') { all = 'all', copyrightOnly = 'copyrightOnly' }
  local tokObj = const { token = const '{{image_name}}' }
  export('AgLibraryExif') {
    namingData_imageName = tokObj,
    makeDefaultEvaluators = idFn,
  }
  local function tokStr(v)
    return type(v) == 'table' and table.concat(v, '')
      or tostring(v or '{{image_name}}')
  end
  export('AgNaming') { tokenListToString = tokStr, tokenStringToList = idFn }
  local ioH = { getDngCompatibilityPropertyKey = const 'DNG_compatibility' }
  ioH.getCAIClaimGenerator, ioH.supportsLossyCompressionForDNG =
    const 'LrC', const(true)
  export('AgImageIOHelper')(setmetatable(ioH, { __index = const(noop) }))
  export('AgLibraryFilterUtils') { kComputedIndex = 1, kAIFeatureIndexes = { 2 } }
  export('AgDiskSpaceMonitor')(
    const { checkDiskSpaceIsLow = const(false), close = noop }
  )
  local curMod = const { properties = { whichView = 'grid' } }
  export('AgModuleUtils') {
    getCurrentModuleId = const 'lib',
    getCurrentModule = curMod,
  }
  export('AgLibraryImageSavedSettings') { makeNameForCheckpoint = idFn }
  local acct = setmetatable(
    { isChinaBasedUser = const(false) },
    { __index = const(const(true)) }
  )
  export('AppAccountManager')(acct)
  export('WFImsAppIdentity') { getClientId = const 'TestClient' }
  export('AgEmail') { sendAsEmailAttachments = const(1) }
  local function isHeif(p)
    local e = lower(extOf(p or ''))
    return e == 'heic' or e == 'heif'
  end
  export('AgImageFiles') { isHeifImage = isHeif }
  local cust = setmetatable(
    { getSelectedImageIds = const {} },
    { __index = const(noop) }
  )
  export('AgLibraryCustodian') { get = const(cust) }
  export('AgLibrarySources') { sourceListForLibrary = const(noopMod) }
  local actCat = function()
    return state and state.catalog
  end
  local libMod = { activeCatalog = actCat, activeServer = actCat }
  libMod.didBootstrapActiveCatalog, libMod.withActiveCatalog =
    const(false), noop
  export('AgLibrary')(libMod)
  local function addToLib(p)
    return state and state:photo(p.path, nil, true).id or 1
  end
  export('AgImportSession') { addOnePhotoToLibrary = addToLib }

  local cp = { buildExportProfileMenu = const {} }
  cp.convertToHDRColorSpace = function(cs)
    if cs == 'DisplayP3' or cs == 'p3_hdr' then
      return 'p3_hdr'
    end
    return (cs == 'Rec2020' or cs == 'Rec2020_hdr') and 'Rec2020_hdr'
      or 'sRGB_hdr'
  end
  cp.convertToSDRColorSpace = function(cs)
    if cs == 'p3_hdr' or cs == 'DisplayP3' then
      return 'DisplayP3'
    end
    return cs == 'Rec2020_hdr' and 'Rec2020'
      or ((cs == 'Rec2020' or cs == 'AdobeRGB') and cs or 'sRGB')
  end
  local cpItems = 'kItem_sRGB:sRGB kItem_DisplayP3:DisplayP3 kItem_AdobeRGB:AdobeRGB '
    .. 'kItem_ProPhotoRGB:ProPhotoRGB kItem_Rec2020:Rec2020 kItem_ColorMatchRGB:ColorMatchRGB '
    .. 'kItem_sRGB_hdr:sRGB_hdr kItem_P3_hdr:p3_hdr kItem_Rec2020_hdr:Rec2020_hdr'
  for k, v in cpItems:gmatch('(%S+):(%S+)') do
    cp[k] = { title = v, value = v }
  end
  export('AgColorProfile')(cp)

  local dimFn = function()
    return 64, 48
  end
  local neg = setmetatable(
    { originalFileDimensions = dimFn, croppedDimensions = dimFn },
    { __index = const(const(noopMod)) }
  )
  neg.invalidateReference, neg.close = noop, noop
  local ioMod = {
    defaultCameraRawCompatibilityItem = const(251658240),
    kCurrentRenderingVersion = 5,
    kSuggestedMinimumSizeForAutoSettings = 1024,
  }
  ioMod.getCameraRawMaxImageSide, ioMod.getCameraRawMaxPixelCount =
    const(65000), const(512000000)
  ioMod.openNegativeForTransformation = function(p)
    return (p and FU.exists(p)) and neg or nil
  end
  export('AgImageIO')(ioMod)

  local expMod = { initializeBatchQueue = noop }
  expMod.abortBatchQueueSession = function(id)
    if state.onAbort then
      state.onAbort(id)
    end
    return false
  end
  expMod.getCAIOptionsDefaults =
    const { contentCredentials_include_status = 'exclude' }
  expMod.getUniqueExportSessionId = function()
    state.nextSessionId = state.nextSessionId + 1
    state.sessions[state.nextSessionId] = {}
    return state.nextSessionId
  end
  expMod.getUniqueExportRenditionId = function()
    state.nextRenditionId = state.nextRenditionId + 1
    return state.nextRenditionId
  end
  expMod.doSingleExport = function(p)
    local sid, rid, es =
      p.sessionId or 0, p.renditionId or 0, p.exportSettings or {}
    state.sessions[sid] = state.sessions[sid] or {}
    local dst = join(p.dstDirectoryPath, p.dstFileName)
    local rec = { sessionId = sid, photoId = p.photoId, dstPath = dst }
    rec.enableHDRDisplay, rec.bitDepth = p.enableHDRDisplay, es.export_bitDepth
    rec.colorSpace, rec.sizeDoConstrain =
      es.export_colorSpace, es.size_doConstrain
    rec.sizeMaxWidth, rec.outputSharpeningOn =
      es.size_maxWidth, es.outputSharpeningOn
    rec.watermarkingId, state.lastWatermarkId = state.lastWatermarkId, nil
    state.renderedTasks[#state.renderedTasks + 1] = rec
    if state.holdRender and state.holdRender(rec) then
      state.sessions[sid][rid] = { done = false }
      return true
    end
    local ph = state.photosById[p.photoId]
    if ph and ph.failRender then
      state.sessions[sid][rid] =
        { done = true, success = false, message = tostring(ph.failRender) }
      return true
    end
    local defCs = p.enableHDRDisplay and 'sRGB_hdr' or 'sRGB'
    local tif = state.fixturesDir
      .. '/'
      .. (es.export_colorSpace or defCs)
      .. '.tif'
    tif = FU.exists(tif) and tif
      or (state.fixturesDir .. '/' .. defCs .. '.tif')
    ensureDir(p.dstDirectoryPath)
    local _ = FU.exists(dst) and FU.delete(dst)
    local ok = FU.copy(tif, dst) and FU.exists(dst)
    state.sessions[sid][rid] =
      { done = true, success = not not ok, message = dst }
    return true
  end
  expMod.getBatchTaskStatus = function(rid, sid)
    local t = state.sessions[sid] and state.sessions[sid][rid]
    if not t then
      return false, false, false, nil, false, false
    end
    return t.done, t.success, false, t.message, false, false
  end
  export('AgExport')(expMod)

  local pIdx = { type = const 'LrPhoto' }
  pIdx.getRawMetadata = function(s, k)
    local p = state.photosById[s.__photoId]
    return p
      and (
        k == 'path' and p.path
        or k == 'fileFormat' and p.fileFormat
        or false
      )
  end
  pIdx.getFormattedMetadata = function(s, k)
    local p = state.photosById[s.__photoId]
    return (k == 'fileName' and p) and PU.lastPathComponent(p.path) or ''
  end
  local pMeta = { __index = pIdx }
  local agLrPhoto = {}
  agLrPhoto.wrap = function(_, lib, id)
    return id and setmetatable({ __libraryFile = lib, __photoId = id }, pMeta)
      or nil
  end
  agLrPhoto.unwrap = function(_, p)
    return p.__libraryFile, assert(p.__photoId)
  end
  agLrPhoto.unwrapArray = function(self, photos)
    local ids, lib = {}, nil
    for i, p in ipairs(photos) do
      lib, ids[i] = self:unwrap(p)
    end
    return ids, lib or state.catalog
  end
  export('AgLrPhoto')(agLrPhoto)

  local cIdx = { type = const 'LrCatalog' }
  cIdx.findPhotoByPath = function(s, p)
    local id = state.catalogPhotosByPath[p]
      or state.catalogPhotosByPath[lower(p)]
    return agLrPhoto:wrap(s.__libraryFile, id)
  end
  cIdx.withWriteAccessDo = function(_, _, fn)
    assert(not state.failAddPhotoError, state.failAddPhotoError)
    return fn()
  end
  cIdx.addPhoto = function(s, path, stackWith, pos)
    assert(not pos or stackWith, 'position requires stackWith')
    state.nextPhotoId = state.nextPhotoId + 1
    local id = state.nextPhotoId
    state.photosById[id] =
      { id = id, path = path, fileFormat = string.upper(extOf(path) or 'heic') }
    state.catalogPhotosByPath[path], state.catalogPhotosByPath[lower(path)] =
      id, id
    local sid = stackWith and select(2, agLrPhoto:unwrap(stackWith))
    local rec = {
      id = id,
      path = path,
      stackWith = stackWith,
      stackPhotoId = sid,
      position = pos,
    }
    state.addedCatalogPhotos[#state.addedCatalogPhotos + 1] = rec
    return agLrPhoto:wrap(s.__libraryFile, id)
  end
  local agLrCatalog = {}
  agLrCatalog.wrap = function(_, lib)
    return lib and setmetatable({ __libraryFile = lib }, { __index = cIdx })
      or nil
  end
  agLrCatalog.unwrapNoThrow = function(_, c)
    return type(c) == 'table' and c.__libraryFile or nil
  end
  export('AgLrCatalog')(agLrCatalog)
  local appMod =
    { versionTable = const { major = 15, minor = 6, revision = 0, build = 0 } }
  appMod.activeCatalog = function()
    return agLrCatalog:wrap(state.catalog)
  end
  export('LrApplication')(appMod)

  local function handleDataReq(req)
    local _ = AgEventLoop.canYieldToScheduler()
      and AgEventLoop.yieldToScheduler()
    if req.name == 'destFileName' then
      local p = req.args[1]
      local ph = assert(state.photosById[p.imageId])
      local stem =
        PU.stringByDeletingPathExtension(PU.lastPathComponent(ph.path))
      local ev = p.evaluators or {}
      local raw =
        tostring(p.tokens or '{{image_name}}'):gsub('{{image_[%w]+}}', stem)
      raw = raw:gsub('{{custom_token}}', ev.customString or '')
      raw = raw:gsub('{{naming_sequenceNumber_(%d)Digits?}}', function(d)
        return string.format('%0' .. d .. 'd', ev.sequenceNumber or 1)
      end)
      raw = raw:gsub('{{naming_operationSequence_(%d)Digits?}}', function(d)
        return string.format('%0' .. d .. 'd', ev.operationSequence or 1)
      end)
      local name = FU.makeSafeFileName(raw)
      local ext =
        import('LrExportSettings').extensionForFormat(p.format, extOf(ph.path))
      if ext then
        local c = p.extensionCase
        ext = c == 'lowercase' and lower(ext)
          or (c == 'uppercase' and string.upper(ext) or ext)
        name = PU.stringByAppendingPathExtension(name, ext)
      end
      local dir = p.destDir
      if p.export_destinationType == 'sourceFolder' then
        dir = parent(ph.path)
        local suf = p.export_useSubfolder and p.export_destinationPathSuffix
          or ''
        dir = suf ~= '' and join(dir, suf) or dir
      end
      local dest = join(assert(dir), name)
      return dest, lower(dest) == lower(ph.path)
    elseif req.name == 'photoPathExists' then
      local ph = state.photosById[req.args[1]]
      return ph and ph.path, ph and FU.exists(ph.path), false, nil, false
    elseif req.name == 'renditionSettings' then
      local p = req.args[1]
      state.lastWatermarkId = p.watermarking_id
      local ph = assert(state.photosById[p.imageId])
      local rs = {
        srcPath = ph.path,
        filePath = ph.path,
        destPath = p.destPath,
        isVideo = false,
      }
      rs.srcFileFormat, rs.metadata, rs.orientation = ph.fileFormat, 'xmp', 'AB'
      rs.customMetadata, rs.settings, rs.developSettings = {}, {}, {}
      rs.developSettingsDigest, rs.fileWidth, rs.fileHeight = 'd', 64, 48
      rs.removeLocationMetadata = p.removeLocationMetadata or false
      return rs
    end
    return {}
  end
  export('AgDataRequest') {
    namedRequest = noop,
    waitForNamedRequest = handleDataReq,
  }

  local LrDialogs, AgDialogs = import 'LrDialogs', import 'AgDialogs'
  LrDialogs.stopModalWithResult = function(_, res)
    Mocks.stoppedModalResult = res
  end
  LrDialogs.presentModalDialog = function(args)
    local texts = Mocks.lastStaticTexts
    local buttons = Mocks.lastPushButtons
    Mocks.lastStaticTexts, Mocks.lastPushButtons = {}, {}
    local ch = state.nextCollisionChoice
    ch = type(ch) == 'function' and ch(args) or ch
    state.collisionDialogCalls[#state.collisionDialogCalls + 1] =
      { staticTexts = texts, pushButtons = buttons, choice = ch }
    if ch == 'rename' then
      return 'ok'
    elseif not ch or ch == 'cancel' then
      return 'cancel'
    end
    for _, b in ipairs(buttons) do
      local t = lower(b.title)
      local matchOverwrite = ch == 'overwrite'
        and (t:find('overwrite', 1, true) or t:find('覆盖', 1, true))
      local matchSkip = ch == 'skip'
        and (t:find('skip', 1, true) or t:find('跳过', 1, true))
      if (matchOverwrite or matchSkip) and b.enabled ~= false and b.action then
        Mocks.stoppedModalResult = nil
        b.action(b)
        if Mocks.stoppedModalResult ~= nil then
          return Mocks.stoppedModalResult
        end
      end
    end
    if lower(args and args.otherVerb):find(ch, 1, true) then
      return 'other'
    end
    return ch
  end
  LrDialogs.attachErrorDialogToFunctionContext = noop
  AgDialogs.attachErrorDialogToFunctionContext = noop
  AgDialogs.runOpenPanel = function()
    return state.openPanelPaths
  end
  AgDialogs.promptForActionWithDoNotShow = const 'ok'
  import('AgManyErrorsDialog').showManyErrorsDialog = function(args)
    state.manyErrorsCalls[#state.manyErrorsCalls + 1] = args
    return 1
  end

  local LrView = import 'LrView'
  local rawFactory = LrView.osFactory
  Mocks.lastStaticTexts, Mocks.lastPushButtons = {}, {}
  LrView.osFactory = function(...)
    local f = rawFactory(...)
    return setmetatable({}, {
      __index = function(_, k)
        local m = f[k]
        if k == 'static_text' then
          return function(_, t)
            if type(t) == 'table' and type(t.title) == 'string' then
              Mocks.lastStaticTexts[#Mocks.lastStaticTexts + 1] = t.title
            end
            return m(f, t)
          end
        elseif k == 'push_button' then
          return function(_, t)
            local btn = m(f, t)
            if type(t) == 'table' then
              Mocks.lastPushButtons[#Mocks.lastPushButtons + 1] = {
                title = t.title,
                enabled = t.enabled,
                action = t.action,
                view = btn,
              }
            end
            return btn
          end
        end
        return type(m) == 'function'
            and function(_, ...)
              return m(f, ...)
            end
          or m
      end,
    })
  end
end

function Mocks.resetForTest(testRoot, fixturesDir)
  local FU, PU = import 'AgFileUtils', import 'AgPathUtils'
  local _ = FU.exists(testRoot) and FU.delete(testRoot)
  Mocks.ensureDir(testRoot)
  local std = {}
  for k in ('desktop pictures documents home temp appData'):gmatch('%S+') do
    std[k] = Mocks.ensureDir(testRoot .. '/std/' .. k)
  end
  local catalog = { path = testRoot .. '/Test.lrcat' }
  catalog.variables = { AgMetadata_writeDatesToRaw = false }
  state = { testRoot = testRoot, fixturesDir = fixturesDir, standardDirs = std }
  state.catalog = catalog
  state.nextSessionId, state.nextRenditionId, state.nextPhotoId = 0, 0, 100
  state.sessions, state.renderedTasks, state.cliCalls = {}, {}, {}
  state.photosById, state.catalogPhotosByPath, state.addedCatalogPhotos =
    {}, {}, {}
  state.collisionDialogCalls, state.manyErrorsCalls = {}, {}
  state.nextCollisionChoice, state.realCli = 'cancel', false
  function state.dir(_, rel)
    return Mocks.ensureDir(testRoot .. '/' .. rel)
  end
  function state.photo(_, relOrAbs, failRender, preserve)
    state.nextPhotoId = state.nextPhotoId + 1
    local id = state.nextPhotoId
    local isAbs = relOrAbs:sub(1, 1) == '/'
    local path = isAbs and relOrAbs or (testRoot .. '/' .. relOrAbs)
    local ext = PU.pathExtension(path) or 'CR3'
    if not preserve then
      Mocks.ensureDir(PU.stringByDeletingLastPathComponent(path))
      local _ = FU.exists(path) and FU.delete(path)
      local leaf = lower(ext) == 'heic' and '/original_source.HEIC'
        or '/sRGB.tif'
      assert(FU.copy(fixturesDir .. leaf, path))
    end
    local rec = { id = id, path = path, fileFormat = string.upper(ext) }
    rec.failRender = failRender
    state.photosById[id] = rec
    state.catalogPhotosByPath[path], state.catalogPhotosByPath[lower(path)] =
      id, id
    return {
      id = id,
      path = path,
      lrPhoto = import('AgLrPhoto'):wrap(catalog, id),
    }
  end
  Mocks.lastStaticTexts, Mocks.lastPushButtons = {}, {}
  Mocks.preferences.resetPreferences()
  if Mocks.installedPluginPrefValue then
    Mocks.preferences.user.AgSdkPluginLoader_installedPluginPaths =
      Mocks.installedPluginPrefValue
  end
  return state
end

function Mocks.state()
  return state
end

return Mocks
