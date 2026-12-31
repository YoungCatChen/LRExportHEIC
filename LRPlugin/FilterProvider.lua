-- The legacy filter writes HEIC bytes to Lightroom's requested path. The
-- file extension belongs to the enclosing export service.
local LrPathUtils = import 'LrPathUtils'
local Core = require 'Core'
local Dialog = require 'Dialog'

local Filter = {
  exportPresetFields = Dialog.exportPresetFields,
  startDialog = Dialog.startFilterDialog,
  endDialog = Dialog.endFilterDialog,
}

function Filter.sectionForFilterInDialog(f, p)
  return Dialog.settingsSection(f, p, true)
end

function Filter.postProcessRenderedPhotos(context, filterContext)
  local p = filterContext.propertyTable
  local plan = Core.plan(p)
  local tempDir, cleanup = Core.tempDir(context)
  local photos, jobs = {}, {}
  local firstSettings
  plan.sourceKeys = {}
  local renditions = filterContext:renditions {
    filterSettings = function(target, settings)
      firstSettings = firstSettings or settings
      Core.applyRenderSettings(settings, plan, plan.primaryHDR)
      photos[#photos + 1] = target.photo
      if plan.keep then
        plan.sourceKeys[Core.pathKey(target.photo:getRawMetadata 'path')] = true
      end
      jobs[target] = { index = #photos, settings = settings }
      return LrPathUtils.child(
        tempDir,
        string.format('primary-%05d.tif', #photos)
      )
    end,
  }
  local hdr, hdrSettings =
    Core.startHDR(photos, firstSettings or p, plan, tempDir)
  for source, target in renditions do
    local job = jobs[target]
    local ok, message = Core.encodePhoto(
      plan,
      source,
      hdr[job.index],
      target.destinationPath,
      job.settings,
      hdrSettings,
      tempDir
    )
    target:renditionIsDone(ok, not ok and tostring(message) or nil)
  end
  cleanup()
end

return Filter
