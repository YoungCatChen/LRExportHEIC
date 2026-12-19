local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'

local ServiceSettings = require 'ServiceSettings'

---Plans the final .heic path of every photo in an export service session.
---
---Runs before Lightroom renders anything, so photos that are skipped never
---get rendered and an "ask" collision prompt appears at most once.
local OutputPlanner = {}

local standardFolders = {
  desktop = true,
  documents = true,
  home = true,
  pictures = true,
  videos = true,
}

---@param user UserSettings
---@param stagingPath string
---@param sourcePath string
---@return string directory
local function outputDirectory(user, stagingPath, sourcePath)
  if user.stagesInDestination then
    -- Lightroom rendered into the folder it asked the user for.
    return LrPathUtils.parent(stagingPath)
  end

  local destinationType = user.destinationType
  local directory
  if destinationType == 'specificFolder' then
    directory = user.pathPrefix
  elseif destinationType == 'sourceFolder' then
    directory = LrPathUtils.parent(sourcePath)
  elseif standardFolders[destinationType] then
    directory = LrPathUtils.getStandardFilePath(destinationType)
  end
  if not directory then
    error(
      LOC(
        '$$$/LRExportHEIC/Error/UnknownDestination=Unsupported export '
          .. 'destination: ^1',
        tostring(destinationType)
      )
    )
  end

  local suffix = user.pathSuffix
  if user.useSubfolder and suffix and suffix ~= '' then
    directory = LrPathUtils.child(directory, suffix)
  end
  return directory
end

---Maps a staging TIFF path to the final .heic path requested by the user.
---@param user UserSettings
---@param stagingPath string
---@param sourcePath string
---@return string outputPath
function OutputPlanner.outputPath(user, stagingPath, sourcePath)
  local leafName = LrPathUtils.leafName(stagingPath)
  local prefix = ServiceSettings.STAGING_PREFIX
  if user.stagesInDestination and leafName:sub(1, #prefix) == prefix then
    leafName = leafName:sub(#prefix + 1)
  end
  local extension = user.extensionCase == 'uppercase' and 'HEIC' or 'heic'
  return LrPathUtils.child(
    outputDirectory(user, stagingPath, sourcePath),
    LrPathUtils.replaceExtension(leafName, extension)
  )
end

---@param path string
---@param isTaken fun(path: string): boolean
---@return string uniquePath
local function uniquePath(path, isTaken)
  local basePath = LrPathUtils.removeExtension(path)
  local extension = LrPathUtils.extension(path)
  local index = 2
  local candidate
  repeat
    candidate = string.format('%s-%d.%s', basePath, index, extension)
    index = index + 1
  until not isTaken(candidate)
  return candidate
end

---@class OutputRequest
---@field destinationPath string Lightroom's staging TIFF path.
---@field sourcePath string The photo's original file.

---Computes final paths and resolves collisions for a whole export.
---@param requests OutputRequest[]
---@param user UserSettings
---@param askCollision fun(existingPaths: string[]): string
---  Returns 'overwrite', 'skip', 'rename', or 'cancel'.
---@return (string|false)[]? outputPaths Aligned with requests; false skips a
---  photo. nil when the user cancels.
---@return table<integer, string> failures Messages for photos that cannot be
---  exported, keyed by request index.
function OutputPlanner.plan(requests, user, askCollision)
  local outputPaths = {}
  local failures = {}
  local existingPaths = {}
  for index, request in ipairs(requests) do
    local outputPath = OutputPlanner.outputPath(
      user,
      request.destinationPath,
      request.sourcePath
    )
    local pathType = LrFileUtils.exists(outputPath)
    if pathType == 'file' then
      table.insert(existingPaths, outputPath)
    elseif pathType then
      failures[index] = LOC(
        '$$$/LRExportHEIC/Error/ExpectedFile=Expected a file but found '
          .. 'another filesystem item: ^1',
        outputPath
      )
      outputPath = false
    end
    outputPaths[index] = outputPath
  end

  local handling = user.collisionHandling
  if
    handling ~= 'overwrite'
    and handling ~= 'skip'
    and handling ~= 'rename'
  then
    -- Includes 'ask' and anything unexpected, such as Lightroom's
    -- 'multipleExport' for batch preset exports: never overwrite silently.
    handling = 'ask'
  end
  if #existingPaths > 0 and handling == 'ask' then
    table.sort(existingPaths)
    handling = askCollision(existingPaths)
  end
  if #existingPaths > 0 and handling == 'cancel' then
    return nil, failures
  end

  -- Paths claimed earlier in this export count as taken, so renamed outputs
  -- cannot collide with each other.
  local claimedPaths = {}
  local function isTaken(path)
    return claimedPaths[path] or LrFileUtils.exists(path) and true or false
  end
  for index, outputPath in ipairs(outputPaths) do
    if outputPath and LrFileUtils.exists(outputPath) then
      if handling == 'skip' then
        outputPath = false
      elseif handling == 'rename' then
        outputPath = uniquePath(outputPath, isTaken)
      end
    end
    if outputPath then
      claimedPaths[outputPath] = true
    end
    outputPaths[index] = outputPath
  end
  return outputPaths, failures
end

return OutputPlanner
