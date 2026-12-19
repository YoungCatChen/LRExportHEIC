-- Tests the export service's settings redirection and output planning.

package.path = (arg[0]:match('^(.*)/[^/]+$') or '.')
  .. '/?.lua;'
  .. package.path
local Support = require 'lua_test_support'
local OutputPlanner = require 'OutputPlanner'
local ServiceSettings = require 'ServiceSettings'

local expect = Support.expect

local function userSettings(overrides)
  local settings = {
    LR_export_destinationType = 'specificFolder',
    LR_export_destinationPathPrefix = '/exports',
    LR_export_useSubfolder = false,
    LR_collisionHandling = 'ask',
  }
  for key, value in pairs(overrides or {}) do
    settings[key] = value
  end
  Support.files[settings.LR_export_destinationPathPrefix or ''] = 'directory'
  ServiceSettings.redirectToStaging(settings)
  return settings
end

local function planOne(user, stagingPath, answer)
  local asked
  local paths = OutputPlanner.plan(
    { { destinationPath = stagingPath, sourcePath = '/photos/a/IMG.jpg' } },
    user,
    function(existingPaths)
      asked = existingPaths
      return answer
    end
  )
  return paths and paths[1], asked
end

-- updateExportSettings saves the user's choices and redirects to staging.
Support.reset()
local settings = userSettings {
  LR_export_useSubfolder = true,
  LR_export_destinationPathSuffix = 'sub',
  LR_reimportExportedPhoto = true,
}
expect(settings.LR_export_destinationType, 'tempFolder', 'redirect to temp')
expect(settings.LR_collisionHandling, 'overwrite', 'staging overwrites')
expect(settings.LR_reimportExportedPhoto, false, 'staging not imported')
expect(settings.HEICUserSettings.collisionHandling, 'ask', 'saved collision')
expect(settings.HEICUserSettings.reimport, true, 'saved reimport')

-- A second call, as made for an export filter's child session, keeps the
-- originally saved choices.
ServiceSettings.redirectToStaging(settings)
expect(
  settings.HEICUserSettings.destinationType,
  'specificFolder',
  'idempotent destination'
)
expect(settings.HEICUserSettings.collisionHandling, 'ask', 'idempotent ask')

-- The dialog's Done button also calls updateExportSettings; leave it alone.
Support.reset()
local observers = {}
local dialogSettings = {
  LR_export_destinationType = 'desktop',
  LR_exportFiltersFromThisPlugin = {},
}
function dialogSettings:addObserver(key, _, handler)
  observers[key] = handler
end
function dialogSettings:removeObserver(key)
  observers[key] = nil
end
ServiceSettings.startDialog(dialogSettings)
ServiceSettings.redirectToStaging(dialogSettings)
expect(dialogSettings.LR_export_destinationType, 'desktop', 'dialog untouched')
expect(dialogSettings.HEICUserSettings, nil, 'dialog not saved')
expect(dialogSettings.LR_cantExportBecause, nil, 'export allowed')

-- Inserting this plug-in's post-process action blocks the export.
dialogSettings.LR_exportFiltersFromThisPlugin = { ['Export HEIC'] = 1 }
observers.LR_exportFiltersFromThisPlugin(nil, dialogSettings)
assert(dialogSettings.LR_cantExportBecause, 'filter blocks export')
ServiceSettings.endDialog(dialogSettings)
expect(dialogSettings.LR_cantExportBecause, nil, 'block cleared on close')
expect(dialogSettings.HEICServiceDialogOpen, false, 'warning flag off')
expect(observers.LR_exportFiltersFromThisPlugin, nil, 'observer removed')

-- Choose-later renders into the chosen folder with a staging prefix.
Support.reset()
settings = userSettings {
  LR_export_destinationType = 'chooseLater',
  LR_renamingTokensOn = false,
}
expect(settings.LR_export_destinationType, 'chooseLater', 'chooseLater kept')
expect(settings.LR_tokens, 'lrexportheic-staging-{{image_name}}', 'prefix')
expect(settings.LR_renamingTokensOn, true, 'prefix needs renaming')
expect(
  OutputPlanner.outputPath(
    settings.HEICUserSettings,
    '/picked/lrexportheic-staging-IMG-2.tif',
    '/photos/a/IMG.jpg'
  ),
  '/picked/IMG-2.heic',
  'chooseLater strips prefix'
)

-- A missing specific folder makes Lightroom ask too.
Support.reset()
settings = {
  LR_export_destinationType = 'specificFolder',
  LR_export_destinationPathPrefix = '/gone',
  LR_renamingTokensOn = true,
  LR_tokens = '{{custom_token}}',
}
ServiceSettings.redirectToStaging(settings)
expect(settings.LR_tokens, 'lrexportheic-staging-{{custom_token}}', 'gone')

-- Output directories for each destination type.
Support.reset()
local function outputFor(overrides)
  local user = userSettings(overrides).HEICUserSettings
  return OutputPlanner.outputPath(user, '/tmp/x/IMG.tif', '/photos/a/IMG.jpg')
end
expect(outputFor {}, '/exports/IMG.heic', 'specific folder')
expect(
  outputFor {
    LR_export_useSubfolder = true,
    LR_export_destinationPathSuffix = 'sub',
  },
  '/exports/sub/IMG.heic',
  'subfolder'
)
expect(
  outputFor { LR_export_destinationType = 'sourceFolder' },
  '/photos/a/IMG.heic',
  'source folder'
)
expect(
  outputFor { LR_export_destinationType = 'desktop' },
  '/Users/me/desktop/IMG.heic',
  'standard folder'
)
expect(
  outputFor { LR_extensionCase = 'uppercase' },
  '/exports/IMG.HEIC',
  'uppercase extension'
)

-- Collision handling.
local function collisionUser(handling)
  Support.reset()
  local user =
    userSettings({ LR_collisionHandling = handling }).HEICUserSettings
  Support.files['/exports/IMG.heic'] = 'file'
  return user
end
expect(
  planOne(collisionUser('overwrite'), '/tmp/x/IMG.tif'),
  '/exports/IMG.heic',
  'overwrite'
)
expect(planOne(collisionUser('skip'), '/tmp/x/IMG.tif'), false, 'skip')
local renameUser = collisionUser('rename')
Support.files['/exports/IMG-2.heic'] = 'file'
expect(planOne(renameUser, '/tmp/x/IMG.tif'), '/exports/IMG-3.heic', 'rename')

local path, asked = planOne(collisionUser('ask'), '/tmp/x/IMG.tif', 'skip')
expect(path, false, 'asked skip')
expect(asked and asked[1], '/exports/IMG.heic', 'asked with existing paths')
expect(
  planOne(collisionUser('ask'), '/tmp/x/IMG.tif', 'cancel'),
  nil,
  'asked cancel'
)
expect(
  planOne(collisionUser('multipleExport'), '/tmp/x/IMG.tif', 'overwrite'),
  '/exports/IMG.heic',
  'unknown handling asks'
)

-- No prompt when nothing collides.
Support.reset()
local noCollisionPath, noCollisionAsked =
  planOne(userSettings().HEICUserSettings, '/tmp/x/IMG.tif', 'cancel')
expect(noCollisionPath, '/exports/IMG.heic', 'no collision')
expect(noCollisionAsked, nil, 'no prompt without collision')

-- Renamed outputs in one export never collide with each other.
local batchUser = collisionUser('rename')
Support.files['/exports/IMG-2.heic'] = 'file'
local batch = OutputPlanner.plan({
  { destinationPath = '/tmp/x/IMG.tif', sourcePath = '/photos/a/IMG.jpg' },
  { destinationPath = '/tmp/y/IMG.tif', sourcePath = '/photos/b/IMG.jpg' },
}, batchUser, function() end)
expect(batch[1], '/exports/IMG-3.heic', 'batch rename first')
expect(batch[2], '/exports/IMG-4.heic', 'batch rename second')

-- A directory in the way fails only that photo.
local directoryUser = collisionUser('overwrite')
Support.files['/exports/IMG.heic'] = 'directory'
local directoryPaths, directoryFailures = OutputPlanner.plan(
  { { destinationPath = '/tmp/x/IMG.tif', sourcePath = '/photos/a/IMG.jpg' } },
  directoryUser,
  function() end
)
expect(directoryPaths[1], false, 'directory collision path')
assert(directoryFailures[1], 'directory collision reported')

-- End to end through the provider with a fake Lightroom export.
Support.reset()
local executedCommands = {}
local deletedPaths = {}
local createdDirectories = {}
Support.modules.LrFileUtils.delete = function(path)
  table.insert(deletedPaths, path)
  Support.files[path] = nil
end
Support.modules.LrFileUtils.createAllDirectories = function(path)
  createdDirectories[path] = true
  Support.files[path] = 'directory'
end
Support.modules.LrFileUtils.readFile = function()
  return ''
end
Support.modules.LrTasks = {
  pcall = pcall,
  execute = function(command)
    table.insert(executedCommands, command)
    local outputPath = command:match("'([^']+)' > ")
    Support.files[outputPath] = 'file'
    return 0
  end,
}
Support.modules.LrExportSession = function()
  error('no alternate session expected')
end
Support.modules.LrDialogs.presentModalDialog = function()
  error('no prompt expected')
end
local addedPhotos = {}
Support.modules.LrApplication = {
  activeCatalog = function()
    return {
      findPhotoByPath = function()
        return nil
      end,
      withWriteAccessDo = function(_, _, action)
        action()
      end,
      addPhoto = function(_, path, stackWith, position)
        table.insert(addedPhotos, { path, stackWith, position })
      end,
    }
  end,
}
Support.modules.LrView = {}
Support.modules.LrBinding = {}
Support.modules.LrColor = function() end
_PLUGIN = { path = '/plugin', id = 'test.plugin' }

local ServiceProvider = require 'ServiceProvider'

local function fakeRendition(name)
  local rendition = {
    destinationPath = '/tmp/staging/' .. name .. '.tif',
    photo = {
      getRawMetadata = function()
        return '/photos/' .. name .. '.jpg'
      end,
    },
  }
  function rendition:skipRender()
    self.wasSkipped = true
  end
  function rendition:waitForRender()
    Support.files[self.destinationPath] = 'file'
    return true, self.destinationPath
  end
  function rendition:uploadFailed(message)
    self.failure = message
  end
  return rendition
end

local renditions = { fakeRendition('A'), fakeRendition('B') }
local function iterate()
  local index = 0
  return function()
    index = index + 1
    if renditions[index] then
      return index, renditions[index]
    end
  end
end
local exportSettings = {
  LR_export_destinationType = 'specificFolder',
  LR_export_destinationPathPrefix = '/exports',
  LR_collisionHandling = 'skip',
  LR_reimportExportedPhoto = true,
  LR_reimport_stackWithOriginal = false,
  LR_reimport_stackWithOriginal_position = 'below',
  HEICQuality = 75,
  HEICBitDepth = 10,
  HEICColorSpace = 'SRGB',
}
Support.files['/exports'] = 'directory'
Support.files['/exports/A.heic'] = 'file'
ServiceProvider.updateExportSettings(exportSettings)
ServiceProvider.processRenderedPhotos({}, {
  propertyTable = exportSettings,
  exportSession = {
    renditions = iterate,
    countRenditions = function()
      return #renditions
    end,
  },
  configureProgress = function() end,
  renditions = function()
    return iterate()
  end,
})
expect(renditions[1].wasSkipped, true, 'existing output skipped')
expect(renditions[2].wasSkipped, nil, 'new output rendered')
expect(renditions[2].failure, nil, 'new output succeeded')
expect(#executedCommands, 1, 'one encoder run')
assert(
  executedCommands[1]:find("'/tmp/staging/B.tif' '/exports/B.heic'", 1, true),
  'encoder reads staging TIFF and writes final path: ' .. executedCommands[1]
)
expect(Support.files['/tmp/staging/B.tif'], nil, 'staging TIFF deleted')
expect(#addedPhotos, 1, 'one photo added to catalog')
expect(addedPhotos[1][1], '/exports/B.heic', 'catalog gets the HEIC')
expect(addedPhotos[1][3], nil, 'no stacking position without stacking')

print('Service tests passed.')
