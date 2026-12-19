local LrFileUtils = import 'LrFileUtils'

---Redirects the export service's Lightroom rendering to a staging TIFF.
---
---Lightroom applies its destination, collision, and catalog settings to the
---file it renders. For the service that file is only a staging TIFF, so the
---user's choices are saved under HEICUserSettings and Lightroom is told to
---render somewhere harmless. The service later applies the saved choices to
---the final .heic file.
local ServiceSettings = {}

---Prefix that keeps a staging TIFF from colliding with the user's files when
---Lightroom has to render it into the destination folder.
ServiceSettings.STAGING_PREFIX = 'lrexportheic-staging-'

---Set while the export dialog shows the service. Lightroom also calls
---updateExportSettings when the user clicks Done and then saves the settings
---as preferences, so the dialog's settings must not be redirected. The
---post-process action shares this property table and binds to the key.
ServiceSettings.DIALOG_OPEN_KEY = 'HEICServiceDialogOpen'
local DIALOG_OPEN_KEY = ServiceSettings.DIALOG_OPEN_KEY

---@param settings table<string, any>
---@return boolean
local function lightroomChoosesFolder(settings)
  -- Lightroom asks for a folder before export in these cases and keeps the
  -- answer to itself, so the staging TIFF must be rendered there to learn it.
  local destinationType = settings.LR_export_destinationType
  if destinationType == 'chooseLater' then
    return true
  end
  local prefix = settings.LR_export_destinationPathPrefix
  return destinationType == 'specificFolder'
    and not (prefix and LrFileUtils.exists(prefix) == 'directory')
end

---@class UserSettings
---@field destinationType string
---@field pathPrefix string?
---@field useSubfolder boolean
---@field pathSuffix string?
---@field collisionHandling string
---@field extensionCase string?
---@field reimport boolean
---@field stackWithOriginal boolean
---@field stackPosition string?
---@field renamingTokensOn boolean
---@field tokens string?
---@field stagesInDestination boolean

---@param settings table<string, any>
---@return UserSettings
local function captureUserSettings(settings)
  return {
    destinationType = settings.LR_export_destinationType,
    pathPrefix = settings.LR_export_destinationPathPrefix,
    useSubfolder = settings.LR_export_useSubfolder or false,
    pathSuffix = settings.LR_export_destinationPathSuffix,
    collisionHandling = settings.LR_collisionHandling or 'ask',
    extensionCase = settings.LR_extensionCase,
    reimport = settings.LR_reimportExportedPhoto or false,
    stackWithOriginal = settings.LR_reimport_stackWithOriginal or false,
    stackPosition = settings.LR_reimport_stackWithOriginal_position,
    renamingTokensOn = settings.LR_renamingTokensOn or false,
    tokens = settings.LR_tokens,
    stagesInDestination = lightroomChoosesFolder(settings),
  }
end

---@param settings table<string, any>
---@return boolean
function ServiceSettings.hasOwnFilter(settings)
  return next(settings.LR_exportFiltersFromThisPlugin or {}) ~= nil
end

---@return string message
function ServiceSettings.removeFilterMessage()
  return LOC(
    '$$$/LRExportHEIC/UI/RemoveFilter=Remove the Export HEIC '
      .. 'post-process action; Export HEIC already writes HEIC files.'
  )
end

local filterObserver = {}

---Blocks export while this plug-in's post-process action is also inserted:
---the filter would encode HEIF data into the service's staging TIFF.
---@param observer table
---@param propertyTable table<string, any>
local function updateCanExport(observer, propertyTable)
  if ServiceSettings.hasOwnFilter(propertyTable) then
    propertyTable.LR_cantExportBecause = ServiceSettings.removeFilterMessage()
  else
    propertyTable.LR_cantExportBecause = nil
  end
end

---@param propertyTable table<string, any>
function ServiceSettings.startDialog(propertyTable)
  propertyTable[DIALOG_OPEN_KEY] = true
  propertyTable:addObserver(
    'LR_exportFiltersFromThisPlugin',
    filterObserver,
    updateCanExport
  )
  updateCanExport(filterObserver, propertyTable)
end

---@param propertyTable table<string, any>
function ServiceSettings.endDialog(propertyTable)
  propertyTable:removeObserver('LR_exportFiltersFromThisPlugin', filterObserver)
  propertyTable.LR_cantExportBecause = nil
  -- false, not nil: Lightroom may not propagate nil, and the filter's
  -- warning would then stay visible after switching to another service.
  propertyTable[DIALOG_OPEN_KEY] = false
end

---Saves the user's settings and redirects Lightroom's rendering.
---
---Idempotent: Lightroom calls it again with the already redirected settings
---when an export filter starts a child session.
---@param settings table<string, any>
function ServiceSettings.redirectToStaging(settings)
  if settings[DIALOG_OPEN_KEY] then
    return
  end
  if settings.HEICUserSettings == nil then
    settings.HEICUserSettings = captureUserSettings(settings)
  end
  local user = settings.HEICUserSettings

  settings.LR_collisionHandling = 'overwrite'
  settings.LR_reimportExportedPhoto = false
  if user.stagesInDestination then
    local tokens = user.renamingTokensOn and user.tokens or '{{image_name}}'
    settings.LR_renamingTokensOn = true
    settings.LR_tokens = ServiceSettings.STAGING_PREFIX .. tokens
  else
    settings.LR_export_destinationType = 'tempFolder'
  end
end

---@param settings table<string, any>
---@return UserSettings
function ServiceSettings.userSettings(settings)
  return assert(
    settings.HEICUserSettings,
    'updateExportSettings did not save the user settings'
  )
end

return ServiceSettings
