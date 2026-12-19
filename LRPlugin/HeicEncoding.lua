local LrExportSession = import 'LrExportSession'
local LrFileUtils = import 'LrFileUtils'
local LrLogger = import 'LrLogger'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'

local RenderSettings = require 'RenderSettings'

---Encodes one photo from Lightroom renditions. Shared by the export filter
---and the export service; neither Lightroom adapter lives here.
local HeicEncoding = {}
local logger = LrLogger('ExportHEIC')
logger:enable('print')

---@class SourceRendition
---@field photo any
---@field waitForRender fun(self: any): boolean, string

---Waits for a Lightroom rendition and checks that it has the expected format.
---@param rendition SourceRendition
---@param profile RenderProfile
---@return string path
function HeicEncoding.waitForRender(rendition, profile)
  local success, pathOrMessage = rendition:waitForRender()
  if not success then
    error(
      LOC(
        '$$$/LRExportHEIC/Error/RenditionFailed=^1 rendition failed: ^2',
        profile.label,
        tostring(pathOrMessage)
      )
    )
  end
  local extension = string.lower(LrPathUtils.extension(pathOrMessage) or '')
  if not profile.extensions[extension] then
    error(
      LOC(
        '$$$/LRExportHEIC/Error/UnexpectedRendition=Lightroom returned an '
          .. 'unexpected ^1 rendition: ^2',
        profile.label,
        tostring(pathOrMessage)
      )
    )
  end
  return pathOrMessage
end

---@param value any
---@return string quotedValue
local function shellQuote(value)
  return "'" .. tostring(value):gsub("'", "'\"'\"'") .. "'"
end

---@param status number
---@return number exitCode
local function decodeExitStatus(status)
  if status >= 256 then
    return math.floor(status / 256)
  end
  return status
end

---@param path string
---@return string output
local function readEncoderOutput(path)
  if not LrFileUtils.exists(path) then
    return ''
  end
  local readSucceeded, contentsOrError = pcall(LrFileUtils.readFile, path)
  if not readSucceeded then
    return LOC(
      '$$$/LRExportHEIC/Error/ReadEncoderOutput=Could not read encoder output: ^1',
      tostring(contentsOrError)
    )
  end

  local contents = contentsOrError:gsub('%s+$', '')
  local maximumLength = 16384
  if #contents > maximumLength then
    return contents:sub(1, maximumLength)
      .. LOC '$$$/LRExportHEIC/Error/EncoderOutputTruncated=^n... encoder output truncated ...'
  end
  return contents
end

---@class EncodeArgs
---@field plan ExportPlan
---@field workingSpace WorkingSpace
---@field photo any
---@field sharedRenderSettings table<string, any>
---@field renderPrimary fun(): string Returns the rendered primary TIFF.
---@field outputPath string

---Renders the alternate in a separate Lightroom export session.
---@param args EncodeArgs
---@return string path
local function renderAlternate(args)
  local profile = assert(args.plan.alternateProfile)
  local destinationPath = assert(args.workingSpace.alternatePath)

  local alternateSettings = args.plan:makeAlternateSessionSettings(
    args.sharedRenderSettings,
    destinationPath
  )
  if args.plan.keepIntermediates then
    RenderSettings.writeDump(
      alternateSettings,
      args.workingSpace.alternateSettingsPath
    )
  end

  local exportSession = LrExportSession {
    photosToExport = { args.photo },
    exportSettings = alternateSettings,
  }
  exportSession:doExportOnCurrentTask()

  for _, rendition in exportSession:renditions() do
    local renderedPath = HeicEncoding.waitForRender(rendition, profile)
    if renderedPath ~= destinationPath then
      error(
        LOC(
          '$$$/LRExportHEIC/Error/UnexpectedAlternatePath=Lightroom rendered '
            .. 'the alternate to an unexpected path: ^1; expected: ^2',
          renderedPath,
          destinationPath
        )
      )
    end
    return renderedPath
  end

  error(
    LOC(
      '$$$/LRExportHEIC/Error/MissingRendition=Lightroom did not produce an ^1 rendition',
      profile.label
    )
  )
end

---Invokes the Swift encoder and reports its captured diagnostics.
---@param encoderCommand string
---@param logPath string
local function runEncoder(encoderCommand, logPath)
  local executedCommand = encoderCommand
    .. ' > '
    .. shellQuote(logPath)
    .. ' 2>&1'
  local status = LrTasks.execute(executedCommand)
  local encoderOutput = readEncoderOutput(logPath)

  if status ~= 0 then
    local exitCode = decodeExitStatus(status)
    local message = LOC(
      '$$$/LRExportHEIC/Error/EncoderFailed=HEIC encoder failed with exit '
        .. 'code ^1 (raw status ^2)^nCommand: ^3',
      exitCode,
      status,
      encoderCommand
    )
    if encoderOutput ~= '' then
      message = message
        .. LOC '$$$/LRExportHEIC/Error/EncoderOutput=^nOutput:^n'
        .. encoderOutput
    end
    error(message)
  end

  if encoderOutput ~= '' then
    logger:info('HEIC encoder output:\n' .. encoderOutput)
  end
end

---Renders the primary and optional alternate inputs, then encodes the HEIC.
---
---Never raises: failures are returned as a localized message. The working
---space is cleaned up before returning.
---@param args EncodeArgs
---@return boolean succeeded
---@return string message
function HeicEncoding.encode(args)
  local primaryPath
  local alternatePath
  local callSucceeded, resultOrError = LrTasks.pcall(function()
    primaryPath = args.renderPrimary()
    if args.plan.renderAlternate then
      alternatePath = renderAlternate(args)
    end
    runEncoder(
      args.plan:encoderCommand(primaryPath, alternatePath, args.outputPath),
      args.workingSpace.logPath
    )
    return LOC(
      '$$$/LRExportHEIC/Status/Exported=Exported HEIC to ^1',
      args.outputPath
    )
  end)

  local message = resultOrError
  if not callSucceeded then
    message = LOC(
      '$$$/LRExportHEIC/Error/ProcessingFailed=Rendition processing failed: ^1',
      tostring(resultOrError)
    )
  end

  if args.plan.keepIntermediates and primaryPath then
    local paths = { primaryPath }
    if alternatePath then
      table.insert(paths, alternatePath)
    end
    local pathList = table.concat(paths, ', ')
    logger:info('Intermediate TIFFs: ' .. pathList)
    message = message
      .. LOC(
        '$$$/LRExportHEIC/Status/IntermediateTIFFs=; intermediate TIFFs: ^1',
        pathList
      )
  end

  args.workingSpace:cleanup()

  if callSucceeded then
    logger:info(message)
  else
    logger:error(message)
  end
  return callSucceeded, message
end

return HeicEncoding
