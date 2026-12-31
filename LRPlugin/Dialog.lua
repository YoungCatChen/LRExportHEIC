local LrBinding = import 'LrBinding'
local LrColor = import 'LrColor'
local LrView = import 'LrView'
local Core = require 'Core'
local bind, share = LrView.bind, LrView.share

local Dialog = {}
Dialog.exportPresetFields = {
  { key = 'HEICQuality', default = 75 },
  { key = 'HEICUseSizeLimit', default = false },
  { key = 'HEICSizeLimit', default = 3000 },
  { key = 'HEICMinQuality', default = 10 },
  { key = 'HEICMaxQuality', default = 90 },
  { key = 'HEICColorSpace', default = 'SRGB' },
  { key = 'HEICBitDepth', default = 10 },
  { key = 'HEICUseHDR', default = false },
  { key = 'HEICHDRMode', default = 'sdrAndGain' },
  { key = 'HEICKeepIntermediates', default = false },
}

-- Clicking Done calls updateExportSettings + copyTableToPrefs without calling
-- endDialog (Cancel also skips endDialog), while Export constructs a fresh
-- relay table. A weak-keyed set tracks live dialog relays without persisting
-- synthetic flags into preferences. Service and Filter also share one SDK
-- relay table, so each uses its own 3-arg observer token to avoid detaching
-- the other's clamps on teardown.
local activeServiceDialogs = setmetatable({}, { __mode = 'k' })
local serviceObserverToken, filterObserverToken = {}, {}

function Dialog.serviceActive(p)
  return activeServiceDialogs[p]
end

local function clampColor(_, p)
  local cs = Core.plan(p).colorSpace
  if p.HEICColorSpace ~= cs then
    p.HEICColorSpace = cs
  end
  if p.HEICHDRMode ~= 'sdrAndGain' and p.HEICHDRMode ~= 'hdrOnly' then
    p.HEICHDRMode = 'sdrAndGain'
  end
end

local function clampRange(_, p, key)
  local min, max = tonumber(p.HEICMinQuality), tonumber(p.HEICMaxQuality)
  if min and max and min > max then
    if key == 'HEICMaxQuality' then
      p.HEICMinQuality = max
    else
      p.HEICMaxQuality = min
    end
  end
end

local observers = {
  HEICUseHDR = clampColor,
  HEICColorSpace = clampColor,
  HEICHDRMode = clampColor,
  HEICMinQuality = clampRange,
  HEICMaxQuality = clampRange,
}
local function start(p, owner)
  for key, callback in pairs(observers) do
    p:addObserver(key, owner, callback)
  end
  clampColor(owner, p)
  clampRange(owner, p)
end
local function finish(p, owner)
  for key in pairs(observers) do
    p:removeObserver(key, owner)
  end
end

local function conflictMessage()
  return LOC '$$$/LRExportHEIC/UI/Conflict=Remove the Export HEIC post-process action; the export service already writes HEIC files.'
end
local function updateConflict(_, p)
  p.LR_cantExportBecause = next(p.LR_exportFiltersFromThisPlugin or {})
      and conflictMessage()
    or nil
end
function Dialog.startServiceDialog(p)
  activeServiceDialogs[p] = true
  start(p, serviceObserverToken)
  p:addObserver(
    'LR_exportFiltersFromThisPlugin',
    serviceObserverToken,
    updateConflict
  )
  updateConflict(serviceObserverToken, p)
end
function Dialog.endServiceDialog(p)
  activeServiceDialogs[p] = nil
  finish(p, serviceObserverToken)
  p:removeObserver('LR_exportFiltersFromThisPlugin', serviceObserverToken)
  p.LR_cantExportBecause = nil
end
function Dialog.startFilterDialog(p)
  start(p, filterObserverToken)
end
function Dialog.endFilterDialog(p)
  finish(p, filterObserverToken)
end

-- Keep the sdr/hdr choices in sync with Core.lua's colorSpaces profiles.
local sdr = {
  { title = 'sRGB', value = 'SRGB' },
  { title = 'Display P3', value = 'DisplayP3' },
  { title = 'Adobe RGB', value = 'AdobeRGB1998' },
  { title = 'Rec. 2020', value = 'Rec2020' },
}
local hdr = { sdr[1], sdr[2], sdr[4] }

function Dialog.settingsSection(f, p, isFilter)
  local bySize = bind 'HEICUseSizeLimit'
  local byQuality = LrBinding.negativeOfKey 'HEICUseSizeLimit'
  local function label(title, enabled)
    return f:static_text {
      title = title,
      width = share 'heicLabel',
      alignment = 'right',
      enabled = enabled,
    }
  end
  local function percent(key, enabled, immediate)
    return f:edit_field {
      value = bind(key),
      min = 0,
      max = 100,
      precision = 0,
      width_in_digits = 3,
      enabled = enabled,
      immediate = immediate,
    }
  end
  local function indent()
    return f:spacer { width = share 'heicLabel' }
  end
  local section = {
    title = LOC '$$$/LRExportHEIC/UI/Settings=HEIC Settings',
    bind_to_object = p,
  }
  -- AgUI keeps full layout height for `visible = false` views; omit the
  -- warning unless conflicting. Lightroom calls rebuildDialogSections (and
  -- thus sectionForFilterInDialog) whenever Export To or filters change.
  if isFilter and activeServiceDialogs[p] then
    section[1] = f:static_text {
      title = conflictMessage(),
      width = 535,
      height_in_lines = 2,
      text_color = LrColor(0.8, 0, 0),
    }
  end
  section[#section + 1] = f:column {
    spacing = 8,
    f:row {
      spacing = 24,
      f:row {
        spacing = 6,
        place_vertical = 0,
        label(LOC '$$$/LRExportHEIC/UI/Quality=Quality:', byQuality),
        f:slider {
          value = bind 'HEICQuality',
          min = 0,
          max = 100,
          integral = true,
          width = 135,
          place_vertical = 0.5,
          enabled = byQuality,
        },
        percent('HEICQuality', byQuality, true),
        f:static_text { title = '%', enabled = byQuality },
      },
      f:column {
        spacing = 8,
        f:row {
          spacing = 6,
          f:checkbox {
            title = LOC '$$$/LRExportHEIC/UI/LimitSize=Limit file size to:',
            value = bySize,
          },
          f:edit_field {
            value = bind 'HEICSizeLimit',
            min = 1,
            max = 1000000,
            precision = 0,
            increment = 100,
            large_increment = 1000,
            width_in_digits = 6,
            enabled = bySize,
          },
          f:static_text { title = 'KB', enabled = bySize },
        },
        f:row {
          spacing = 6,
          f:static_text {
            title = LOC '$$$/LRExportHEIC/UI/QualityRange=Quality Range:',
            enabled = bySize,
          },
          -- Keep Min/Max deferred (not immediate): live keystroke clamping
          -- would slam Min=30 down to 5 on the first digit when typing 50
          -- over Max=80.
          percent('HEICMinQuality', bySize),
          f:static_text { title = '–', enabled = bySize },
          percent('HEICMaxQuality', bySize),
          f:static_text { title = '%', enabled = bySize },
        },
      },
    },
    f:row {
      margin_top = 12,
      spacing = 6,
      label(LOC '$$$/LRExportHEIC/UI/ColorSpace=Color Space:'),
      f:popup_menu {
        value = bind 'HEICColorSpace',
        width = 155,
        items = bind {
          key = 'HEICUseHDR',
          transform = function(v)
            return v and hdr or sdr
          end,
        },
      },
      f:spacer { width = 12 },
      f:static_text { title = LOC '$$$/LRExportHEIC/UI/BitDepth=Bit Depth:' },
      f:popup_menu {
        value = bind 'HEICBitDepth',
        items = {
          {
            title = LOC '$$$/LRExportHEIC/UI/Bits8=8 bits/component',
            value = 8,
          },
          {
            title = LOC '$$$/LRExportHEIC/UI/Bits10=10 bits/component',
            value = 10,
          },
        },
      },
    },
    f:row {
      spacing = 6,
      indent(),
      f:checkbox {
        title = LOC '$$$/LRExportHEIC/UI/HDROutput=HDR Output:',
        value = bind 'HEICUseHDR',
      },
      f:popup_menu {
        value = bind 'HEICHDRMode',
        enabled = bind 'HEICUseHDR',
        items = {
          {
            title = LOC '$$$/LRExportHEIC/UI/SDRAndGain=SDR primary + HDR gain map (Recommended)',
            value = 'sdrAndGain',
          },
          {
            title = LOC '$$$/LRExportHEIC/UI/HDROnly=HDR primary only',
            value = 'hdrOnly',
          },
        },
      },
    },
    f:row {
      margin_top = 12,
      spacing = 6,
      indent(),
      f:checkbox {
        title = LOC '$$$/LRExportHEIC/UI/KeepIntermediates=Keep intermediate files',
        value = bind 'HEICKeepIntermediates',
        tooltip = LOC '$$$/LRExportHEIC/UI/KeepIntermediatesTip=Keep the TIFFs, export settings, and encoder log next to each output.',
      },
    },
  }
  return section
end

return Dialog
