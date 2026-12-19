-- Tests which settings the HDR alternate rendering shares, and the dump.

package.path = (arg[0]:match('^(.*)/[^/]+$') or '.')
  .. '/?.lua;'
  .. package.path
local Support = require 'lua_test_support'
local RenderSettings = require 'RenderSettings'

local expect = Support.expect

local shared = RenderSettings.captureShared {
  LR_size_maxWidth = 2000,
  LR_outputSharpeningOn = true,
  LR_useWatermark = true,
  LR_watermarking_id = 'mark',
  LR_format = 'TIFF',
  LR_export_destinationType = 'specificFolder',
  LR_metadata_keywordOptions = 'flat',
  HEICQuality = 75,
  ['< contents >'] = { LR_size_doConstrain = true },
}
expect(shared.LR_size_maxWidth, 2000, 'shares size')
expect(shared.LR_size_doConstrain, true, 'shares nested size')
expect(shared.LR_outputSharpeningOn, true, 'shares sharpening')
expect(shared.LR_useWatermark, true, 'shares watermark switch')
expect(shared.LR_watermarking_id, 'mark', 'shares watermark')
expect(shared.LR_format, nil, 'format not shared')
expect(shared.LR_export_destinationType, nil, 'destination not shared')
expect(shared.LR_metadata_keywordOptions, nil, 'metadata not shared')
expect(shared.HEICQuality, nil, 'plug-in settings not shared')

local dumpPath = os.tmpname()
RenderSettings.writeDump({
  LR_tokens = 'a"b',
  LR_reimport = { stack = true },
  HEICQuality = 75,
  other_password = 'secret',
}, dumpPath)
local file = assert(io.open(dumpPath))
local dump = file:read('*a')
file:close()
os.remove(dumpPath)
expect(
  dump,
  'HEICQuality = 75\nLR_reimport = { stack = true }\nLR_tokens = "a\\"b"\n',
  'dump'
)

print('Render settings tests passed.')
