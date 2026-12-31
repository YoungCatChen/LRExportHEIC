-- Rendering and encoding shared by the export service and legacy filter.
local LrExportSession = import 'LrExportSession'
local LrDate = import 'LrDate'
local F = import 'LrFileUtils'
local P = import 'LrPathUtils'
local LrTasks = import 'LrTasks'
local LrUUID = import 'LrUUID'
local LrStringUtils = import 'LrStringUtils'

local Core = {}
-- Keep these render profiles in sync with Dialog.lua's sdr/hdr menu items.
local colorSpaces = {
  SRGB = { 'sRGB', 'sRGB_hdr' },
  DisplayP3 = { 'DisplayP3', 'p3_hdr' },
  AdobeRGB1998 = { 'AdobeRGB' },
  Rec2020 = { 'Rec2020', 'Rec2020_hdr' },
}

local function integer(value, default, min, max)
  return math.min(
    max,
    math.max(min, math.floor((tonumber(value) or default) + 0.5))
  )
end

-- Presets are input: normalize one local batch configuration without writing
-- the user's choices back to the Lightroom settings relay.
function Core.plan(p)
  local hdr = p.HEICUseHDR == true
  local cs = p.HEICColorSpace
  local space = colorSpaces[cs]
  local min = integer(p.HEICMinQuality, 10, 0, 100)
  return {
    colorSpace = space and (not hdr or space[2]) and cs or 'SRGB',
    primaryHDR = hdr and p.HEICHDRMode == 'hdrOnly',
    alternateHDR = hdr and p.HEICHDRMode ~= 'hdrOnly',
    keep = p.HEICKeepIntermediates == true,
    depth = tonumber(p.HEICBitDepth) == 8 and 8 or 10,
    quality = integer(p.HEICQuality, 75, 0, 100) / 100,
    limit = p.HEICUseSizeLimit
      and integer(p.HEICSizeLimit, 3000, 1, 1000000) * 1000,
    min = min / 100,
    max = integer(p.HEICMaxQuality, 90, min, 100) / 100,
  }
end

function Core.applyRenderSettings(p, plan, hdr)
  p.LR_format = 'TIFF'
  p.LR_export_bitDepth = 16
  p.LR_tiff_compressionMethod = 'compressionMethod_ZIP'
  p.LR_maximumCompatibility = false
  p.LR_enableHDRDisplay = hdr
  p.LR_export_enableHDRDisplay = hdr
  p.LR_export_colorSpace = colorSpaces[plan.colorSpace][hdr and 2 or 1]
end

local function allPairs(t)
  if type(t.pairs) == 'function' then
    return t:pairs()
  end
  return pairs(t)
end

-- The private, UUID-based directory is also the token passed through the
-- SDK settings relay. A late callback after startup timeout cannot render.
local workers = {}

function Core.runWorker(context, exportContext)
  local worker = workers[exportContext.propertyTable.workerToken]
  if not worker or worker.stop then
    return
  end
  worker.entered = true
  context:addCleanupHandler(function()
    worker.stopped = true
  end)
  exportContext:renditions { stopIfCanceled = true }
  worker.started = true
  while not worker.stop do
    LrTasks.sleep(0.05)
  end
  -- Returning lets the SDK stopRendering/abort this specific session.
end

function Core.startHDR(photos, parent, plan, dir)
  if not plan.alternateHDR or #photos == 0 then
    return {}
  end
  local settings = {
    LR_exportServiceProvider = 'net.youngcat.LRExportHEIC',
    workerToken = dir,
    -- Use specificFolder owned by the parent session: Lightroom's tempFolder
    -- deletes self.tempDir the instant the last TIFF finishes rendering,
    -- before ConvertToHeic finishes encoding tail photos.
    LR_export_destinationType = 'specificFolder',
    LR_export_destinationPathPrefix = dir,
    LR_export_useSubfolder = false,
    LR_collisionHandling = 'overwrite',
    LR_reimportExportedPhoto = false,
    LR_includeVideoFiles = false,
    LR_renamingTokensOn = true,
    LR_tokens = 'hdr_{{naming_sequenceNumber_5Digits}}',
    LR_initialSequenceNumber = 1,
    LR_extensionCase = 'lowercase',
    LR_useWatermark = parent.LR_useWatermark,
    LR_watermarking_id = parent.LR_watermarking_id,
  }
  for k, v in allPairs(parent) do
    if
      type(k) == 'string'
      and (k:find '^LR_size_' or k:find '^LR_outputSharpening')
    then
      settings[k] = v
    end
  end
  Core.applyRenderSettings(settings, plan, true)
  local worker = { started = false, stop = false, stopped = false }
  workers[dir] = worker
  local session =
    LrExportSession { photosToExport = photos, exportSettings = settings }
  local handles = {}
  for _, r in session:renditions() do
    handles[#handles + 1] = r
  end
  -- A premature waitForRender starts the session a second time. Wait for
  -- the actual startRendering call rather than guessing scheduler latency.
  session:doExportOnNewTask()
  local deadline = LrDate.currentTime() + 30
  while
    not worker.started
    and not worker.stopped
    and LrDate.currentTime() < deadline
  do
    LrTasks.sleep(0.01)
  end
  if not worker.started then
    error(
      LOC '$$$/LRExportHEIC/Error/WorkerStart=The HDR render session did not start.',
      0
    )
  end
  LrTasks.sleep(0.1)
  return handles, settings
end

-- standardizePath resolves .. and /tmp aliases, not user symlinks or Finder
-- aliases; resolve the parent directory too for outputs not yet on disk.
function Core.pathKey(path)
  path = P.standardizePath(path)
  local parent = P.parent(path)
  local physical =
    P.child(F.resolveAllAliases(parent) or parent, P.leafName(path))
  physical = F.resolveAllAliases(physical) or physical
  return LrStringUtils.lower(P.standardizePath(physical))
end

local function remove(path)
  if path and F.exists(path) then
    F.delete(path)
  end
end

function Core.tempDir(context)
  local dir = P.child(
    P.getStandardFilePath 'temp',
    'LRExportHEIC-' .. LrUUID.generateUUID()
  )
  assert(F.createAllDirectories(dir))
  local function cleanup()
    local worker = workers[dir]
    if worker then
      worker.stop = true
      while worker.entered and not worker.stopped do
        LrTasks.sleep(0.01)
      end
      workers[dir] = nil
    end
    remove(dir)
  end
  context:addCleanupHandler(cleanup)
  return dir, cleanup
end

local function move(src, dst)
  if Core.pathKey(src) ~= Core.pathKey(dst) then
    if not F.move(src, dst) then
      assert(F.copy(src, dst))
      remove(src)
    end
  end
  return dst
end

local function dump(settings, path)
  local lines = {}
  for k, v in allPairs(settings) do
    if type(k) == 'string' and (k:find '^LR_' or k:find '^HEIC') then
      local value = type(v) == 'string' and string.format('%q', v)
        or tostring(v)
      lines[#lines + 1] = k .. ' = ' .. value
    end
  end
  table.sort(lines)
  local f = assert(io.open(path, 'w'))
  f:write(table.concat(lines, '\n'), '\n')
  f:close()
end

local function quote(s)
  return "'" .. s:gsub("'", "'\"'\"'") .. "'"
end

local function runEncoder(plan, primary, alternate, output, log)
  local bin =
    P.child(_PLUGIN.path, 'ConverterWrapper.app/Contents/MacOS/ConvertToHeic')
  local quality = plan.limit
      and string.format(
        '--size-limit %d --min-quality %s --max-quality %s',
        plan.limit,
        plan.min,
        plan.max
      )
    or '--quality ' .. plan.quality
  local cmd = table.concat({
    quote(bin),
    '--verbose --output-bit-depth',
    plan.depth,
    quality,
    plan.primaryHDR and '--hdr-from' or '--sdr-from',
    quote(primary),
    alternate and ('--hdr-from ' .. quote(alternate)) or '',
    quote(output),
    '>',
    quote(log),
    '2>&1',
  }, ' ')
  local status = LrTasks.execute(cmd)
  if status ~= 0 then
    -- ManyErrors groups by exact message. Keep verbose, path-specific detail
    -- in the sidecar log; use the diagnostic and stable input roles in the UI.
    local text = F.exists(log) and F.readFile(log) or ''
    local reason = text:match('[Ee]rror:%s*([^\r\n]+)')
      or text:match('([^\r\n]+)%s*$')
      or ''
    local roles = { [primary] = '<primary>', [output] = '<output>' }
    if alternate then
      roles[alternate] = '<alternate>'
    end
    for path, role in pairs(roles) do
      reason = reason:gsub(path:gsub('(%W)', '%%%1'), role)
    end
    error(
      LOC(
        '$$$/LRExportHEIC/Error/EncoderFailed=HEIC encoder failed (exit code ^1): ^2',
        status >= 256 and math.floor(status / 256) or status,
        reason
      ),
      0
    )
  end
end

-- Catch errors at the photo boundary; both successful renders are owned by
-- this call even when the other rendition fails. Never delete a render error
-- string as if it were a pathname.
function Core.encodePhoto(
  plan,
  primary,
  alternate,
  output,
  primarySettings,
  hdrSettings,
  tempDir
)
  local primaryPath, hdrPath, logPath
  local ok, message = LrTasks.pcall(function()
    local pOK, p = primary:waitForRender()
    if pOK then
      primaryPath = p
    end
    if alternate then
      local hOK, h = alternate:waitForRender()
      if not hOK then
        error(h, 0)
      end
      hdrPath = h
    end
    if not pOK then
      error(p, 0)
    end
    local input, hdr = primaryPath, hdrPath
    local log
    if plan.keep then
      local dir = output .. '-intermediates'
      local kind = F.exists(dir)
      if kind and kind ~= 'directory' then
        error(
          LOC(
            '$$$/LRExportHEIC/Error/NotAFile=Cannot overwrite a non-file item: ^1',
            dir
          ),
          0
        )
      end
      assert(F.createAllDirectories(dir))
      for _, leaf in ipairs {
        'primary.tif',
        'alternate-hdr.tif',
        'alternate-export-settings.txt',
        'primary-export-settings.txt',
        'encoder-output.log',
      } do
        local path = P.child(dir, leaf)
        if F.exists(path) then
          if plan.sourceKeys[Core.pathKey(path)] then
            error(
              LOC(
                '$$$/LRExportHEIC/Error/OverwriteSource=Refusing to overwrite the source photo: ^1',
                path
              ),
              0
            )
          elseif F.exists(path) ~= 'file' then
            error(
              LOC(
                '$$$/LRExportHEIC/Error/NotAFile=Cannot overwrite a non-file item: ^1',
                path
              ),
              0
            )
          end
          assert(F.delete(path))
        end
      end
      input = move(primaryPath, P.child(dir, 'primary.tif'))
      primaryPath = nil
      if hdrPath then
        hdr = move(hdrPath, P.child(dir, 'alternate-hdr.tif'))
        hdrPath = nil
        dump(hdrSettings, P.child(dir, 'alternate-export-settings.txt'))
      end
      dump(primarySettings, P.child(dir, 'primary-export-settings.txt'))
      log = P.child(dir, 'encoder-output.log')
    else
      logPath = P.child(tempDir, 'encoder.log')
      log = logPath
    end
    runEncoder(plan, input, hdr, output, log)
  end)
  -- Delete ~100MB staging TIFFs per photo in normal mode (and on pre-move
  -- failure); keep mode clears primaryPath/hdrPath to nil after moving them.
  remove(primaryPath)
  remove(hdrPath)
  remove(logPath)
  return ok, message
end

return Core
