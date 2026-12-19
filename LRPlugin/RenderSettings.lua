local LrLogger = import 'LrLogger'

---Export settings shared by the two Lightroom renderings, plus diagnostics.
local RenderSettings = {}
local logger = LrLogger('ExportHEIC')
logger:enable('print')

---@param exportSettings table<string, any>
---@return table<string, any> flattenedSettings
local function flatten(exportSettings)
  local result = {}
  local nested = exportSettings['< contents >']
  if type(nested) == 'table' then
    for key, value in pairs(nested) do
      result[key] = value
    end
  end
  for key, value in pairs(exportSettings) do
    if key ~= '< contents >' then
      result[key] = value
    end
  end
  return result
end

---@param key any
---@return boolean
local function shouldShare(key)
  -- Copy only pixel-affecting settings: the encoder reads metadata from the
  -- primary rendition alone, and destination, format, and plug-in settings
  -- belong to the independent alternate session.
  return type(key) == 'string'
    and (
      key:match('^LR_size_') ~= nil
      or key:match('^LR_outputSharpening') ~= nil
      or key == 'LR_useWatermark'
      or key == 'LR_watermarking_id'
    )
end

---Captures settings that both Lightroom renderings must share.
---@param exportSettings table<string, any>
---@return table<string, any> sharedRenderSettings
function RenderSettings.captureShared(exportSettings)
  local result = {}
  for key, value in pairs(flatten(exportSettings)) do
    if shouldShare(key) then
      result[key] = value
    end
  end
  return result
end

---@param value any
---@return string serialized
local function serialize(value)
  if type(value) == 'string' then
    return string.format('%q', value)
  elseif type(value) ~= 'table' then
    return tostring(value)
  end
  local items = {}
  for key, item in pairs(value) do
    local rendered = type(item) == 'table' and tostring(item) or serialize(item)
    table.insert(items, tostring(key) .. ' = ' .. rendered)
  end
  table.sort(items)
  return '{ ' .. table.concat(items, ', ') .. ' }'
end

---Writes Lightroom and plug-in settings for diagnosing an export.
---@param exportSettings table<string, any>
---@param path string
function RenderSettings.writeDump(exportSettings, path)
  local lines = {}
  for key, value in pairs(flatten(exportSettings)) do
    -- Other plug-ins' settings may hold credentials; leave them out.
    if type(key) == 'string' and (key:match('^LR_') or key:match('^HEIC')) then
      table.insert(lines, key .. ' = ' .. serialize(value))
    end
  end
  table.sort(lines)

  local file, openError = io.open(path, 'w')
  if not file then
    logger:warn('Could not write export settings: ' .. tostring(openError))
    return
  end
  file:write(table.concat(lines, '\n'), '\n')
  file:close()
end

return RenderSettings
