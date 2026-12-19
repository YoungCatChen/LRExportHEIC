local ExportPlan = require 'ExportPlan'
local HeicEncoding = require 'HeicEncoding'
local Model = require 'Model'
local RenderSettings = require 'RenderSettings'
local UI = require 'UI'
local WorkingSpace = require 'WorkingSpace'

---Legacy post-process action: encodes HEIF data into the path that Lightroom
---requested, so the file keeps Lightroom's extension (normally .jpg).

---@param functionContext any
---@param filterContext any
local function postProcessRenderedPhotos(functionContext, filterContext)
  local properties = filterContext.propertyTable
  local plan = ExportPlan.new(properties)

  -- Lightroom calls filterSettings before each rendition is yielded below;
  -- remember what it computed for that rendition.
  local preparedByRendition = {}
  functionContext:addCleanupHandler(function()
    for _, prepared in pairs(preparedByRendition) do
      prepared.workingSpace:cleanup()
    end
  end)

  local renditionOptions = {
    filterSettings = function(renditionToSatisfy, exportSettings)
      local workingSpace = WorkingSpace.new(
        renditionToSatisfy.destinationPath,
        plan.keepIntermediates
      )
      preparedByRendition[renditionToSatisfy] = {
        workingSpace = workingSpace,
        sharedRenderSettings = RenderSettings.captureShared(exportSettings),
      }
      plan:applyPrimaryRenderSettings(exportSettings)
      if plan.keepIntermediates then
        RenderSettings.writeDump(
          exportSettings,
          workingSpace.primarySettingsPath
        )
      end
      return workingSpace.primaryPath
    end,
  }

  for sourceRendition, renditionToSatisfy in
    filterContext:renditions(renditionOptions)
  do
    local prepared = preparedByRendition[renditionToSatisfy]
    local succeeded, message = HeicEncoding.encode {
      plan = plan,
      workingSpace = prepared.workingSpace,
      photo = sourceRendition.photo,
      sharedRenderSettings = prepared.sharedRenderSettings,
      renderPrimary = function()
        return HeicEncoding.waitForRender(sourceRendition, plan.primaryProfile)
      end,
      outputPath = renditionToSatisfy.destinationPath,
    }
    renditionToSatisfy:renditionIsDone(succeeded, message)
    preparedByRendition[renditionToSatisfy] = nil
    if not succeeded then
      break
    end
  end
end

return {
  exportPresetFields = Model.exportPresetFields,
  startDialog = UI.startDialog,
  endDialog = UI.endDialog,
  sectionForFilterInDialog = UI.sectionForFilter,
  postProcessRenderedPhotos = postProcessRenderedPhotos,
}
