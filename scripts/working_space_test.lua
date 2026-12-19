-- Tests the per-photo working directory layout.

package.path = (arg[0]:match('^(.*)/[^/]+$') or '.')
  .. '/?.lua;'
  .. package.path
local Support = require 'lua_test_support'

local deleted = {}
Support.modules.LrFileUtils.createAllDirectories = function(path)
  Support.files[path] = 'directory'
end
Support.modules.LrFileUtils.delete = function(path)
  table.insert(deleted, path)
  Support.files[path] = nil
end

local WorkingSpace = require 'WorkingSpace'
local expect = Support.expect

-- Kept intermediates live next to the output and start empty.
Support.reset()
Support.files['/out/IMG.heic-intermediates'] = 'directory'
local kept = WorkingSpace.new('/out/IMG.heic', true)
expect(deleted[1], '/out/IMG.heic-intermediates', 'stale folder cleared')
expect(kept.primaryPath, '/out/IMG.heic-intermediates/primary.tif', 'primary')
expect(
  kept.alternatePath,
  '/out/IMG.heic-intermediates/alternate-hdr.tif',
  'alternate'
)
expect(kept.logPath, '/out/IMG.heic-intermediates/encoder-output.log', 'log')
deleted = {}
kept:cleanup()
expect(#deleted, 0, 'kept folder survives cleanup')

-- Otherwise the same layout goes in a temporary folder that is removed.
Support.reset()
local temporary = WorkingSpace.new('/out/IMG.heic', false)
assert(
  temporary.directory:find('^/Users/me/temp/lr%-export%-heic%-'),
  'temporary folder: ' .. temporary.directory
)
expect(
  temporary.primaryPath,
  temporary.directory .. '/primary.tif',
  'temporary primary'
)
temporary:cleanup()
expect(deleted[1], temporary.directory, 'temporary folder removed')

print('Working space tests passed.')
