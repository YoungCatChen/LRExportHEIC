-- Export Service Provider: renders 16-bit TIFFs through Lightroom and writes
-- the final .heic files into the user's chosen destination.
local LrDialogs = import 'LrDialogs'
local LrErrors = import 'LrErrors'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'

local Core = require 'Core'
local Dialog = require 'Dialog'

-- Staging names get a unique sequence prefix so Lightroom never appends
-- `-N` inside its single temp folder; the prefix is stripped afterwards.
-- Six bytes of the staging NAME_MAX budget buy this disambiguation.
local STAGING_PREFIX = '{{naming_sequenceNumber_5Digits}}_'
local SAVED_KEY = 'originalDestination'

local Service = {
  allowFileFormats = { 'TIFF' },
  canExportVideo = false,
  hideSections = { 'video', 'fileSettings' },
  exportPresetFields = Dialog.exportPresetFields,
  startDialog = Dialog.startServiceDialog,
  endDialog = Dialog.endServiceDialog,
}

function Service.sectionsForTopOfDialog(f)
  return {
    {
      title = LOC '$$$/LRExportHEIC/UI/OutputSection=HEIC Output',
      f:static_text {
        title = LOC '$$$/LRExportHEIC/UI/ServiceDescription=Lightroom renders a temporary TIFF, so the filename preview may show .tif.^nThe exported file ends in .heic.',
        width = 535,
        height_in_lines = 2,
      },
    },
  }
end

function Service.sectionsForBottomOfDialog(f, p)
  return { Dialog.settingsSection(f, p) }
end

-- Captures the user's destination choices once, then redirects Lightroom's
-- own render to a uniquely named staging TIFF in its temp folder.
function Service.updateExportSettings(p)
  if Dialog.serviceActive(p) or p.workerToken then
    return
  end
  if not p[SAVED_KEY] then
    p[SAVED_KEY] = {
      type = p.LR_export_destinationType,
      prefix = p.LR_export_destinationPathPrefix,
      useSubfolder = p.LR_export_useSubfolder,
      suffix = p.LR_export_destinationPathSuffix,
      collision = p.LR_collisionHandling,
      reimport = p.LR_reimportExportedPhoto,
      stack = p.LR_reimport_stackWithOriginal,
      position = p.LR_reimport_stackWithOriginal_position,
      extensionCase = p.LR_extensionCase,
      tokens = p.LR_renamingTokensOn and (p.LR_tokens or '')
        or '{{image_name}}',
    }
  end
  p.LR_export_destinationType = 'tempFolder'
  p.LR_export_useSubfolder = false
  p.LR_collisionHandling = 'overwrite'
  p.LR_reimportExportedPhoto = false
  p.LR_renamingTokensOn = true
  p.LR_tokens = STAGING_PREFIX .. p[SAVED_KEY].tokens
  local plan = Core.plan(p)
  Core.applyRenderSettings(p, plan, plan.primaryHDR)
end

local function destinationDir(dest, photo)
  local dir
  if dest.type == 'sourceFolder' then
    dir = LrPathUtils.parent(photo:getRawMetadata 'path')
  elseif dest.type == 'specificFolder' or dest.type == 'chooseLater' then
    dir = dest.prefix
  else
    dir = LrPathUtils.getStandardFilePath(dest.type)
  end
  if not dir or LrFileUtils.exists(dir) ~= 'directory' then
    LrErrors.throwUserError(
      LOC(
        '$$$/LRExportHEIC/Error/MissingFolder=The destination folder is missing: ^1',
        tostring(dir)
      )
    )
  end
  if dest.useSubfolder and (dest.suffix or '') ~= '' then
    dir = LrPathUtils.child(dir, dest.suffix)
    assert(LrFileUtils.createAllDirectories(dir))
  end
  return LrPathUtils.standardizePath(dir)
end

-- Turns a staging TIFF path back into the intended logical stem without
-- parsing trailing `-N` suffixes (which would corrupt dates like 2026-12-29).
-- Empty token evaluations fall back to `_`, matching AgFileUtils.makeSafeFileName
-- and avoiding empty child/addExtension paths.
local function logicalStem(stagingPath)
  local stem = LrPathUtils.removeExtension(LrPathUtils.leafName(stagingPath))
  stem = stem:gsub('^%d+_', '', 1)
  return stem ~= '' and stem or '_'
end

-- The entire leaf must fit NAME_MAX, including any generated suffix. Lua
-- strings count bytes: don't leave a partial UTF-8 code point at the cut.
local function leafName(stem, n, ext)
  local tail = (n == 1 and '' or '-' .. n) .. ext
  local cut = 256 - #tail
  while cut <= #stem and stem:byte(cut) >= 128 and stem:byte(cut) < 192 do
    cut = cut - 1
  end
  return stem:sub(1, cut - 1) .. tail
end

local function askCollision(existing, wouldOverwriteSource)
  table.sort(existing)
  local f = LrView.osFactory()
  local result = LrDialogs.presentModalDialog {
    title = LOC '$$$/LRExportHEIC/Collision/Title=Files Already Exist',
    contents = f:column {
      f:static_text {
        title = LOC '$$$/LRExportHEIC/Collision/Message=The following files already exist:',
      },
      f:scrolled_view {
        width = 500,
        height = 120,
        f:static_text { title = table.concat(existing, '\n') },
      },
    },
    actionVerb = LOC '$$$/LRExportHEIC/Collision/Rename=Use Unique Names',
    accessoryView = f:row {
      f:push_button {
        title = LOC '$$$/LRExportHEIC/Collision/Overwrite=Overwrite',
        enabled = not wouldOverwriteSource,
        action = function(button)
          LrDialogs.stopModalWithResult(button, 'overwrite')
        end,
      },
      f:push_button {
        title = LOC '$$$/LRExportHEIC/Collision/Skip=Skip',
        action = function(button)
          LrDialogs.stopModalWithResult(button, 'skip')
        end,
      },
    },
  }
  return result == 'ok' and 'rename' or result
end

---@class HEICJob
---@field rendition table Parent LrExportRendition.
---@field photo table LrPhoto.
---@field path string Intended final .heic path.
---@field skip boolean|nil Whether the photo is not exported.
---@field error string|nil Planning failure message.

-- Resolves every final path (and the collision policy) before rendering.
-- Mirrors AgExportSession's two-pass model: preflight disambiguates intra-batch
-- duplicates first so `ask` lists every threatened disk target (including `-2`)
-- and `skip` only skips pre-existing disk/source items rather than dropping
-- same-batch siblings in an empty folder.
local function planJobs(dest, session)
  local jobs, allSourceKeys = {}, {}
  local ext = dest.extensionCase == 'uppercase' and '.HEIC' or '.heic'
  for _, r in session:renditions() do
    jobs[#jobs + 1] = {
      rendition = r,
      photo = r.photo,
      stem = logicalStem(r.destinationPath),
      dir = destinationDir(dest, r.photo),
    }
    allSourceKeys[Core.pathKey(r.photo:getRawMetadata 'path')] = true
  end

  local function allocate(job, used, avoidDisk)
    local n = 1
    while true do
      local path = LrPathUtils.child(job.dir, leafName(job.stem, n, ext))
      local key = Core.pathKey(path)
      local kind, source = LrFileUtils.exists(path), allSourceKeys[key]
      if not used[key] and not (avoidDisk and (kind or source)) then
        used[key] = true
        return path, kind, source
      end
      n = n + 1
    end
  end
  local preflight, existing, wouldOverwriteSource = {}, {}, false
  for _, job in ipairs(jobs) do
    local path, kind, source = allocate(job, preflight, false)
    if kind or source then
      existing[#existing + 1] = path
    end
    wouldOverwriteSource = wouldOverwriteSource
      or source
      or (kind and kind ~= 'file')
  end

  local policy = dest.collision
  local known = { overwrite = true, skip = true, rename = true }
  if not known[policy] then
    policy = #existing > 0 and askCollision(existing, wouldOverwriteSource)
      or 'rename'
    if not known[policy] then
      LrErrors.throwCanceled()
    end
  end

  local claimed = {}
  for _, job in ipairs(jobs) do
    local path, kind, source = allocate(job, claimed, policy == 'rename')
    job.path = path
    if policy == 'skip' and (kind or source) then
      job.skip = true
    elseif kind and kind ~= 'file' then
      job.error = LOC(
        '$$$/LRExportHEIC/Error/NotAFile=Cannot overwrite a non-file item: ^1',
        job.path
      )
    elseif source then
      job.error = LOC(
        '$$$/LRExportHEIC/Error/OverwriteSource=Refusing to overwrite the source photo: ^1',
        job.path
      )
    end
  end
  return jobs, allSourceKeys
end

local function reimport(dest, catalog, photo, path)
  return LrTasks.pcall(function()
    if catalog:findPhotoByPath(path) then
      return
    end
    catalog:withWriteAccessDo(
      LOC '$$$/LRExportHEIC/Catalog/Add=Add Exported HEIC',
      function()
        if dest.stack then
          catalog:addPhoto(path, photo, dest.position or 'below')
        else
          catalog:addPhoto(path)
        end
      end,
      { timeout = 30 }
    )
  end)
end

function Service.processRenderedPhotos(functionContext, exportContext)
  local p = exportContext.propertyTable
  if p.workerToken then
    return Core.runWorker(functionContext, exportContext)
  end
  if next(p.LR_exportFiltersFromThisPlugin or {}) ~= nil then
    error(
      LOC '$$$/LRExportHEIC/Error/ServiceAndFilter=Export HEIC cannot be used as both the export service and a post-process action.'
    )
  end
  local dest, plan, session =
    p[SAVED_KEY], Core.plan(p), exportContext.exportSession

  local jobs, sources = planJobs(dest, session)
  plan.sourceKeys = sources
  local tempDir, cleanup = Core.tempDir(functionContext)

  local hdrPhotos = {}
  for _, job in ipairs(jobs) do
    if job.skip or job.error then
      job.rendition:skipRender()
    elseif plan.alternateHDR then
      hdrPhotos[#hdrPhotos + 1] = job.photo
      job.hdrIndex = #hdrPhotos
    end
  end
  local hdrRenditions, hdrSettings = Core.startHDR(hdrPhotos, p, plan, tempDir)

  exportContext:configureProgress {
    title = LOC(
      '$$$/LRExportHEIC/Progress=Exporting ^1 HEIC photos',
      session:countRenditions()
    ),
  }
  local i = 0
  for _, r in exportContext:renditions { stopIfCanceled = true } do
    i = i + 1
    local job = jobs[i]
    if job.error then
      r:uploadFailed(job.error)
    elseif not job.skip then
      local ok, message = Core.encodePhoto(
        plan,
        r,
        hdrRenditions[job.hdrIndex],
        job.path,
        p,
        hdrSettings,
        tempDir
      )
      if ok and dest.reimport then
        ok, message = reimport(dest, session.catalog, job.photo, job.path)
      end
      if not ok then
        r:uploadFailed(tostring(message))
      end
    end
  end
  cleanup()
end

return Service
