-- Offscreen Cocoa UI screenshot renderer and geometry/typing verifier.
-- Renders real Lightroom AgUI / LrView sections to PNG + JSON without opening
-- any visible window or requiring macOS Screen Recording permissions.
local cfg = assert(_G.__HOST_CONFIG, 'Missing __HOST_CONFIG')
local jsonRel =
  '/Contents/Frameworks/AgKernel.framework/Resources/JSON20100507.lua'
local JSON = assert(loadfile(cfg.lrcApp .. jsonRel))()
local Obs = import 'AgObservations'
local LrFU = import 'LrFileUtils'
export 'AgPreferences' {
  user = Obs.makeTable(),
  startup = Obs.makeTable(),
  system = Obs.makeTable(),
}
export 'AgImageMetadataIOUtils' {
  traceLogger = function()
    return function() end
  end,
}
export 'LrExportSession' {}

local V, LV, S = import 'AgView', import 'LrView', import 'AgSectionedDialog'
local width = cfg.mode == 'zh_cn' and 760 or 600
local translations, modules = {}, {}
if cfg.mode == 'zh_cn' then
  for line in io.lines(cfg.pluginPath .. '/TranslatedStrings_zh_cn.txt') do
    local key, value = line:match('^"([^=]+)=(.*)"$')
    if key then
      translations[key] = value
    end
  end
end

local env = setmetatable({
  LOC = function(text)
    local key, fallback = text:match('^(.-)=(.*)$')
    return (translations[key] or fallback):gsub('%^n', '\n')
  end,
}, { __index = _G })
function env.require(name)
  if not modules[name] then
    local loader = assert(loadfile(cfg.pluginPath .. '/' .. name .. '.lua'))
    setfenv(loader, env)
    modules[name] = loader()
  end
  return modules[name]
end

local service = env.require 'ServiceProvider'
local filter = env.require 'FilterProvider'
local p =
  import('AgSdkPropertyTable').makeObservableTable('net.youngcat.LRExportHEIC')
for _, field in ipairs(service.exportPresetFields) do
  p[field.key] = field.default
end
p.HEICMinQuality, p.HEICMaxQuality = 30, 80

local base = LV.osFactory()
local fields = {}
local f = setmetatable({}, {
  __index = function(_, key)
    return function(_, args)
      local binding = args.value
      local view = base[key](base, args)
      if key == 'edit_field' and type(binding) == 'table' and binding.key then
        fields[binding.key] = view
      end
      return view
    end
  end,
})

local function panel(section)
  section.expanded, section.id, section.bind_to_object = true, 'Final', p
  local well = S.well_holder {
    width = width,
    height = 280,
    sections = { S.section(section) },
    bind_to_object = p,
  }
  local root = V.osFactory():view {
    width = width,
    auto_layout = true,
    size = 'small',
    bind_to_object = p,
    well,
  }
  V.finalizeCreation(root)
  return root
end

local leafControls = {
  NSButton = true,
  NSTextField = true,
  NSPopUpButton = true,
  NSSlider = true,
}

local function checkNoHorizontalClip(node, originX, paneWidth, label)
  local x = originX + (tonumber(node.x) or 0)
  local w = tonumber(node.width) or 0
  if
    not node.hidden
    and not node.hiddenAncestor
    and leafControls[node.class]
  then
    assert(
      x + w <= paneWidth + 2,
      string.format(
        '%s clipped horizontally in %s: %s right=%.1f > %d',
        tostring(node.title or node.text or node.class),
        label,
        node.class,
        x + w,
        paneWidth
      )
    )
  end
  for _, child in ipairs(node.children or {}) do
    checkNoHorizontalClip(child, x, paneWidth, label)
  end
end

local function capture(root, name)
  V.relayout(root)
  root:layoutFinished()
  local stem = cfg.workDir .. '/screenshots/final-' .. cfg.mode .. '-' .. name
  __capture(root, stem)
  local tree = JSON.decode(assert(LrFU.readFile(stem .. '.json')))
  assert(tree.windowVisible == false, 'offscreen window must stay hidden')
  checkNoHorizontalClip(tree, 0, width, cfg.mode .. '-' .. name)
end

filter.startDialog(p)
capture(panel(filter.sectionForFilterInDialog(f, p)), 'filter')
p.LR_exportFiltersFromThisPlugin = { 'Export HEIC' }
service.startDialog(p)
capture(panel(filter.sectionForFilterInDialog(f, p)), 'conflict')
capture(panel(service.sectionsForTopOfDialog(f, p)[1]), 'top')
local bottom = panel(service.sectionsForBottomOfDialog(f, p)[1])
capture(bottom, 'settings')
p.HEICUseHDR, p.HEICUseSizeLimit = true, true
capture(bottom, 'hdr-size')
__edit(fields.HEICMaxQuality, '5', true, false)
assert(p.HEICMinQuality == 30 and p.HEICMaxQuality == 80)
__edit(fields.HEICMaxQuality, '0', false, false)
__edit(fields.HEICMaxQuality, '', false, true)
assert(p.HEICMinQuality == 30 and p.HEICMaxQuality == 50)
capture(bottom, 'typed50')
print(
  string.format('  [PASS] offscreen_ui_%-38s (6 PNGs, 0 clipped)', cfg.mode)
)
_G.__SUITE_EXIT_CODE = 0
