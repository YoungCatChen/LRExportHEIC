local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'

---@class WorkingSpace
---@field directory string
---@field primaryPath string
---@field alternatePath string
---@field logPath string
---@field primarySettingsPath string
---@field alternateSettingsPath string
---@field private keepFiles boolean
local WorkingSpace = {}
WorkingSpace.__index = WorkingSpace

---@param path string
local function createDirectory(path)
  LrFileUtils.createAllDirectories(path)
  if LrFileUtils.exists(path) ~= 'directory' then
    error(
      LOC(
        '$$$/LRExportHEIC/Error/CreateTempDirectory=Could not create temp directory: ^1',
        path
      )
    )
  end
end

---Allocates one directory for every file produced while encoding a photo.
---
---Preserved intermediates live in a folder named after the final output;
---otherwise the folder is temporary and removed as a unit.
---@param outputPath string
---@param keepIntermediates boolean
---@return WorkingSpace workingSpace
function WorkingSpace.new(outputPath, keepIntermediates)
  local directory
  if keepIntermediates then
    directory = outputPath .. '-intermediates'
    -- Start empty so files from an earlier export cannot be mistaken for
    -- this one's.
    if LrFileUtils.exists(directory) then
      LrFileUtils.delete(directory)
    end
  else
    directory = LrPathUtils.child(
      LrPathUtils.getStandardFilePath('temp'),
      string.format('lr-export-heic-%d-%06d', os.time(), math.random(0, 999999))
    )
  end
  createDirectory(directory)

  return setmetatable({
    directory = directory,
    primaryPath = LrPathUtils.child(directory, 'primary.tif'),
    alternatePath = LrPathUtils.child(directory, 'alternate-hdr.tif'),
    logPath = LrPathUtils.child(directory, 'encoder-output.log'),
    primarySettingsPath = LrPathUtils.child(
      directory,
      'primary-export-settings.txt'
    ),
    alternateSettingsPath = LrPathUtils.child(
      directory,
      'alternate-export-settings.txt'
    ),
    keepFiles = keepIntermediates,
  }, WorkingSpace)
end

---Deletes temporary working files; user-requested intermediates remain.
function WorkingSpace:cleanup()
  if not self.keepFiles and LrFileUtils.exists(self.directory) then
    pcall(LrFileUtils.delete, self.directory)
  end
end

return WorkingSpace
