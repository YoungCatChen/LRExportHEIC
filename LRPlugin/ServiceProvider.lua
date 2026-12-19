local LrApplication = import 'LrApplication'
local LrFileUtils = import 'LrFileUtils'
local LrLogger = import 'LrLogger'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'

local ExportPlan = require 'ExportPlan'
local HeicEncoding = require 'HeicEncoding'
local Model = require 'Model'
local OutputPlanner = require 'OutputPlanner'
local RenderSettings = require 'RenderSettings'
local ServiceSettings = require 'ServiceSettings'
local UI = require 'UI'
local WorkingSpace = require 'WorkingSpace'

---Export service: owns the final destination, so it can write real .heic
---files.
---
---1. updateExportSettings saves the user's destination choices and makes
---   Lightroom render a staging TIFF, normally in a temporary folder.
---2. processRenderedPhotos plans every final path before rendering starts,
---   resolving collisions in one prompt and skipping unwanted renders.
---3. Each staging TIFF is encoded to its final path and then deleted.

local logger = LrLogger('ExportHEIC')
logger:enable('print')

---@param propertyTable table<string, any>
local function startDialog(propertyTable)
  UI.startDialog(propertyTable)
  ServiceSettings.startDialog(propertyTable)
end

---@param propertyTable table<string, any>
---@param why string
local function endDialog(propertyTable, why)
  ServiceSettings.endDialog(propertyTable)
  UI.endDialog(propertyTable, why)
end

---@param exportSettings table<string, any>
local function updateExportSettings(exportSettings)
  local plan = ExportPlan.new(exportSettings)
  plan:applyPrimaryRenderSettings(exportSettings)
  ServiceSettings.redirectToStaging(exportSettings)
end

---@class RenditionPlan
---@field outputPath string?
---@field failure string?

---Plans every final path before Lightroom starts rendering.
---@param exportContext any
---@param user UserSettings
---@return table<any, RenditionPlan>? plans nil when the user cancels.
---  Skipped renditions have no entry.
local function planOutputs(exportContext, user)
  local renditions = {}
  local requests = {}
  for _, rendition in exportContext.exportSession:renditions() do
    table.insert(renditions, rendition)
    table.insert(requests, {
      destinationPath = rendition.destinationPath,
      sourcePath = rendition.photo:getRawMetadata('path'),
    })
  end
  local outputPaths, failures =
    OutputPlanner.plan(requests, user, UI.askCollision)
  if not outputPaths then
    return nil
  end
  local plans = {}
  for index, rendition in ipairs(renditions) do
    if outputPaths[index] then
      plans[rendition] = { outputPath = outputPaths[index] }
    elseif failures[index] then
      -- Still rendered, so Lightroom reports the failure for this photo.
      plans[rendition] = { failure = failures[index] }
    else
      rendition:skipRender()
    end
  end
  return plans
end

---@param path string
local function deleteIfPresent(path)
  if LrFileUtils.exists(path) then
    LrFileUtils.delete(path)
  end
end

---Adds an exported HEIC to the catalog, as Add to This Catalog would.
---@param rendition any
---@param outputPath string
---@param user UserSettings
local function addToCatalog(rendition, outputPath, user)
  local catalog = LrApplication.activeCatalog()
  if catalog:findPhotoByPath(outputPath) then
    -- Overwriting an earlier export; the catalog already points at it.
    return
  end
  local stackWith = user.stackWithOriginal and rendition.photo or nil
  -- addPhoto rejects a stacking position without a photo to stack with.
  local position = stackWith and user.stackPosition or nil
  catalog:withWriteAccessDo(
    LOC '$$$/LRExportHEIC/Catalog/AddPhoto=Add Exported HEIC',
    function()
      catalog:addPhoto(outputPath, stackWith, position)
    end,
    { timeout = 30 }
  )
end

---Encodes one staging TIFF to its final path.
---@param rendition any
---@param outputPath string
---@param plan ExportPlan
---@param exportSettings table<string, any>
---@param sharedRenderSettings table<string, any>
---@return boolean succeeded
---@return string message
local function encodeRendition(
  rendition,
  outputPath,
  plan,
  exportSettings,
  sharedRenderSettings
)
  local prepared, workingSpaceOrError = LrTasks.pcall(function()
    LrFileUtils.createAllDirectories(LrPathUtils.parent(outputPath))
    return WorkingSpace.new(outputPath, plan.keepIntermediates)
  end)
  if not prepared then
    rendition:waitForRender()
    return false, tostring(workingSpaceOrError)
  end
  local workingSpace = workingSpaceOrError
  if plan.keepIntermediates then
    RenderSettings.writeDump(exportSettings, workingSpace.primarySettingsPath)
  end
  return HeicEncoding.encode {
    plan = plan,
    workingSpace = workingSpace,
    photo = rendition.photo,
    sharedRenderSettings = sharedRenderSettings,
    renderPrimary = function()
      local renderedPath =
        HeicEncoding.waitForRender(rendition, plan.primaryProfile)
      if not plan.keepIntermediates then
        return renderedPath
      end
      -- Copy rather than move: the staging folder may be on another volume.
      local copied, reason =
        LrFileUtils.copy(renderedPath, workingSpace.primaryPath)
      if not copied then
        error(
          LOC(
            '$$$/LRExportHEIC/Error/CopyIntermediate=Could not copy ^1 to '
              .. '^2: ^3',
            renderedPath,
            workingSpace.primaryPath,
            tostring(reason)
          )
        )
      end
      return workingSpace.primaryPath
    end,
    outputPath = outputPath,
  }
end

---@param functionContext any
---@param exportContext any
local function processRenderedPhotos(functionContext, exportContext)
  local exportSettings = exportContext.propertyTable
  if ServiceSettings.hasOwnFilter(exportSettings) then
    -- Presets can still combine the two without going through the dialog.
    error(ServiceSettings.removeFilterMessage())
  end

  local user = ServiceSettings.userSettings(exportSettings)
  local plan = ExportPlan.new(exportSettings)
  local sharedRenderSettings = RenderSettings.captureShared(exportSettings)
  local renditionCount = exportContext.exportSession:countRenditions()
  exportContext:configureProgress {
    title = renditionCount == 1
        and LOC '$$$/LRExportHEIC/Service/ProgressOne=Exporting one HEIC photo'
      or LOC(
        '$$$/LRExportHEIC/Service/ProgressMany=Exporting ^1 HEIC photos',
        renditionCount
      ),
  }

  local plans = planOutputs(exportContext, user)
  if not plans then
    logger:info('Export canceled at the HEIC collision prompt')
    return
  end

  for _, rendition in exportContext:renditions { stopIfCanceled = true } do
    local renditionPlan = plans[rendition]
    if renditionPlan then
      local succeeded, message = false, renditionPlan.failure
      if renditionPlan.outputPath then
        succeeded, message = encodeRendition(
          rendition,
          renditionPlan.outputPath,
          plan,
          exportSettings,
          sharedRenderSettings
        )
      else
        rendition:waitForRender()
      end
      LrTasks.pcall(deleteIfPresent, rendition.destinationPath)
      if succeeded and user.reimport then
        local added, reason =
          LrTasks.pcall(addToCatalog, rendition, renditionPlan.outputPath, user)
        if not added then
          succeeded = false
          message = LOC(
            '$$$/LRExportHEIC/Error/AddToCatalog=Exported ^1 but could not '
              .. 'add it to the catalog: ^2',
            renditionPlan.outputPath,
            tostring(reason)
          )
        end
      end
      if not succeeded then
        rendition:uploadFailed(message)
      end
    end
  end
end

return {
  allowFileFormats = { 'TIFF' },
  canExportVideo = false,
  exportPresetFields = Model.exportPresetFields,
  hideSections = { 'video', 'fileSettings' },
  startDialog = startDialog,
  endDialog = endDialog,
  sectionsForTopOfDialog = UI.sectionsForTopOfDialog,
  sectionsForBottomOfDialog = UI.sectionsForBottomOfDialog,
  updateExportSettings = updateExportSettings,
  processRenderedPhotos = processRenderedPhotos,
}
