-- Minimal Lightroom SDK stand-ins for running plug-in modules under stock Lua.

local Support = {}

local scriptDirectory = (arg[0]:match('^(.*)/[^/]+$') or '.')
local repositoryRoot = scriptDirectory:gsub('/?scripts$', '')
if repositoryRoot == '' then
  repositoryRoot = '.'
end
package.path = repositoryRoot .. '/LRPlugin/?.lua;' .. package.path

---Paths that exist in the fake filesystem, mapped to 'file' or 'directory'.
Support.files = {}

local function removeExtension(path)
  return path:match('^(.*)%.[^./]+$') or path
end

Support.modules = {
  LrDialogs = {},
  LrFileUtils = {
    exists = function(path)
      return Support.files[path] or false
    end,
  },
  LrLogger = function()
    return {
      enable = function() end,
      info = function() end,
      warn = function() end,
      error = function() end,
    }
  end,
  LrPathUtils = {
    child = function(directory, leaf)
      return directory .. '/' .. leaf
    end,
    extension = function(path)
      return path:match('%.([^./]+)$')
    end,
    getStandardFilePath = function(which)
      return '/Users/me/' .. which
    end,
    leafName = function(path)
      return path:match('([^/]+)$')
    end,
    parent = function(path)
      return path:match('^(.*)/[^/]+$')
    end,
    removeExtension = removeExtension,
    replaceExtension = function(path, extension)
      return removeExtension(path) .. '.' .. extension
    end,
  },
}

function import(name)
  return assert(Support.modules[name], 'unmocked SDK module: ' .. name)
end

function LOC(value, ...)
  local result = value:match('=(.*)$') or value
  for index = 1, select('#', ...) do
    result = result:gsub('%^' .. index, tostring(select(index, ...)))
  end
  return result
end

function Support.reset()
  Support.files = {}
end

function Support.expect(actual, expected, label)
  assert(
    actual == expected,
    string.format(
      '%s: expected %s, got %s',
      label,
      tostring(expected),
      tostring(actual)
    )
  )
end

return Support
