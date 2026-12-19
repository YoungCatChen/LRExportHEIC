local LrBinding = import 'LrBinding'
local LrColor = import 'LrColor'
local LrDialogs = import 'LrDialogs'
local LrView = import 'LrView'

local Model = require 'Model'
local ServiceSettings = require 'ServiceSettings'

local UI = {}
local dialogObserver = {}

---@param observer table
---@param propertyTable table<string, any>
local function constrainHDRColorSpace(observer, propertyTable)
  local colorSpace = Model.colorSpaces[propertyTable.HEICColorSpace]
  if not colorSpace or propertyTable.HEICUseHDR and not colorSpace.hdr then
    propertyTable.HEICColorSpace = 'SRGB'
  end
end

---@param observer table
---@param propertyTable table<string, any>
local function constrainMinimumQuality(observer, propertyTable)
  local minimum = tonumber(propertyTable.HEICMinQuality)
  local maximum = tonumber(propertyTable.HEICMaxQuality)
  if minimum and maximum and minimum > maximum then
    propertyTable.HEICMaxQuality = minimum
  end
end

---@param observer table
---@param propertyTable table<string, any>
local function constrainMaximumQuality(observer, propertyTable)
  local minimum = tonumber(propertyTable.HEICMinQuality)
  local maximum = tonumber(propertyTable.HEICMaxQuality)
  if minimum and maximum and maximum < minimum then
    propertyTable.HEICMinQuality = maximum
  end
end

---@param propertyTable table<string, any>
function UI.startDialog(propertyTable)
  if
    propertyTable.HEICHDRMode ~= Model.hdrModes.sdrAndGain
    and propertyTable.HEICHDRMode ~= Model.hdrModes.hdrOnly
  then
    propertyTable.HEICHDRMode = Model.hdrModes.sdrAndGain
  end
  propertyTable:addObserver(
    'HEICUseHDR',
    dialogObserver,
    constrainHDRColorSpace
  )
  propertyTable:addObserver(
    'HEICColorSpace',
    dialogObserver,
    constrainHDRColorSpace
  )
  propertyTable:addObserver(
    'HEICMinQuality',
    dialogObserver,
    constrainMinimumQuality
  )
  propertyTable:addObserver(
    'HEICMaxQuality',
    dialogObserver,
    constrainMaximumQuality
  )
  constrainHDRColorSpace(dialogObserver, propertyTable)
  constrainMinimumQuality(dialogObserver, propertyTable)
end

---@param propertyTable table<string, any>
---@param why string
function UI.endDialog(propertyTable, why)
  propertyTable:removeObserver('HEICUseHDR', dialogObserver)
  propertyTable:removeObserver('HEICColorSpace', dialogObserver)
  propertyTable:removeObserver('HEICMinQuality', dialogObserver)
  propertyTable:removeObserver('HEICMaxQuality', dialogObserver)
end

---Builds the HEIC settings section in Lightroom's export dialog.
---@param viewFactory any
---@param propertyTable table<string, any>
---@return table
function UI.sectionForFilterInDialog(viewFactory, propertyTable)
  local f = viewFactory
  local bind = LrView.bind
  local negbind = LrBinding.negativeOfKey
  local encodingLabelWidth = 80
  local qualitySliderWidth = 120
  local hdrLabelWidth = 50
  local adaptiveHDROnly = bind({
    keys = { 'HEICUseHDR', 'HEICHDRMode' },
    operation = function(binder, values)
      return values.HEICUseHDR
        and values.HEICHDRMode == Model.hdrModes.sdrAndGain
    end,
  })

  return {
    title = LOC '$$$/LRExportHEIC/UI/Settings=HEIC Settings',

    f:row {
      fill_horizontal = 0,
      spacing = 12,

      f:group_box {
        title = LOC '$$$/LRExportHEIC/UI/Encoding=Encoding',
        fill_vertical = 1,
        spacing = 8,

        f:row {
          spacing = 4,
          f:static_text {
            title = LOC '$$$/LRExportHEIC/UI/Quality=Quality:',
            enabled = negbind 'HEICUseSizeLimit',
            width = encodingLabelWidth,
            alignment = 'right',
          },
          f:slider {
            value = bind 'HEICQuality',
            enabled = negbind 'HEICUseSizeLimit',
            min = 0,
            max = 100,
            integral = true,
            width = qualitySliderWidth,
            place_vertical = 0.5,
          },
          f:edit_field {
            value = bind 'HEICQuality',
            enabled = negbind 'HEICUseSizeLimit',
            min = 0,
            max = 100,
            precision = 0,
            immediate = true,
            width_in_digits = 3,
          },
          f:static_text {
            title = '%',
            enabled = negbind 'HEICUseSizeLimit',
          },
        },

        f:row {
          spacing = 4,
          f:static_text { width = encodingLabelWidth },
          f:static_text { width = 0 },
          f:checkbox {
            title = LOC '$$$/LRExportHEIC/UI/LimitFileSize=Limit file size to:',
            value = bind 'HEICUseSizeLimit',
          },
          f:edit_field {
            value = bind 'HEICSizeLimit',
            enabled = bind 'HEICUseSizeLimit',
            increment = 100,
            large_increment = 1000,
            min = 1,
            max = 1000000,
            precision = 0,
            immediate = true,
            width_in_digits = 7,
          },
          f:static_text {
            title = 'KB',
            enabled = bind 'HEICUseSizeLimit',
          },
        },

        f:row {
          spacing = 4,
          f:static_text {
            title = LOC '$$$/LRExportHEIC/UI/Minimum=Minimum:',
            enabled = bind 'HEICUseSizeLimit',
            width = encodingLabelWidth,
            alignment = 'right',
          },
          f:slider {
            value = bind 'HEICMinQuality',
            enabled = bind 'HEICUseSizeLimit',
            min = 0,
            max = 100,
            integral = true,
            width = qualitySliderWidth,
            place_vertical = 0.5,
          },
          f:edit_field {
            value = bind 'HEICMinQuality',
            enabled = bind 'HEICUseSizeLimit',
            min = 0,
            max = 100,
            precision = 0,
            immediate = true,
            width_in_digits = 3,
          },
          f:static_text {
            title = '%',
            enabled = bind 'HEICUseSizeLimit',
          },
        },

        f:row {
          spacing = 4,
          f:static_text {
            title = LOC '$$$/LRExportHEIC/UI/Maximum=Maximum:',
            enabled = bind 'HEICUseSizeLimit',
            width = encodingLabelWidth,
            alignment = 'right',
          },
          f:slider {
            value = bind 'HEICMaxQuality',
            enabled = bind 'HEICUseSizeLimit',
            min = 0,
            max = 100,
            integral = true,
            width = qualitySliderWidth,
            place_vertical = 0.5,
          },
          f:edit_field {
            value = bind 'HEICMaxQuality',
            enabled = bind 'HEICUseSizeLimit',
            min = 0,
            max = 100,
            precision = 0,
            immediate = true,
            width_in_digits = 3,
          },
          f:static_text {
            title = '%',
            enabled = bind 'HEICUseSizeLimit',
          },
        },

        f:row {
          spacing = 4,
          f:static_text {
            title = LOC '$$$/LRExportHEIC/UI/BitDepth=Bit Depth:',
            width = encodingLabelWidth,
            alignment = 'right',
          },
          f:popup_menu {
            items = Model.bitDepthItems,
            value = bind 'HEICBitDepth',
            width_in_chars = 15,
          },
        },

        f:row {
          spacing = 4,
          f:static_text {
            title = LOC '$$$/LRExportHEIC/UI/ColorSpace=Color Space:',
            width = encodingLabelWidth,
            alignment = 'right',
          },
          f:popup_menu {
            width_in_chars = 15,
            items = bind({
              key = 'HEICUseHDR',
              transform = Model.colorSpaceItems,
            }),
            value = bind 'HEICColorSpace',
          },
        },
      },

      f:column {
        fill_horizontal = 1,
        spacing = 12,

        f:group_box {
          title = LOC '$$$/LRExportHEIC/UI/HDR=HDR',
          fill_horizontal = 1,
          spacing = 8,

          f:row {
            margin_left = hdrLabelWidth - 8,
            f:checkbox {
              title = LOC '$$$/LRExportHEIC/UI/HDROutput=HDR Output',
              value = bind 'HEICUseHDR',
            },
          },

          f:row {
            spacing = 4,
            f:static_text {
              title = LOC '$$$/LRExportHEIC/UI/Mode=Mode:',
              width = hdrLabelWidth,
              alignment = 'right',
              enabled = bind 'HEICUseHDR',
            },
            f:popup_menu {
              value = bind 'HEICHDRMode',
              enabled = bind 'HEICUseHDR',
              items = Model.hdrModeItems,
              width_in_chars = 26,
            },
            f:static_text {
              title = 'ⓘ',
              visible = adaptiveHDROnly,
              tooltip = LOC(
                '$$$/LRExportHEIC/UI/GainMapLimit=Due to an ImageIO '
                  .. 'limitation, the gain map has a minimum quality of 90%, '
                  .. 'and is always encoded at 8 bits/component.'
              ),
            },
          },

        },

        f:group_box {
          title = LOC '$$$/LRExportHEIC/UI/Diagnostics=Diagnostics',
          fill_horizontal = 1,
          spacing = 8,
          margin_left = 12,

          f:checkbox {
            value = bind 'HEICKeepIntermediates',
            title = LOC '$$$/LRExportHEIC/UI/KeepIntermediates=Keep intermediate files',
            tooltip = LOC(
              '$$$/LRExportHEIC/UI/KeepIntermediatesTooltip=Preserves '
                .. 'Lightroom-rendered encoder inputs next to the output '
                .. 'and dumps export settings for inspection.'
            ),
          },
        },
      },
    },
  }
end

---Builds the post-process action's section, which also warns when the
---Export HEIC service is selected and the action must be removed.
---@param viewFactory any
---@param propertyTable table<string, any>
---@return table
function UI.sectionForFilter(viewFactory, propertyTable)
  local section = UI.sectionForFilterInDialog(viewFactory, propertyTable)
  table.insert(
    section,
    1,
    viewFactory:static_text {
      title = ServiceSettings.removeFilterMessage(),
      text_color = LrColor(0.8, 0, 0),
      visible = LrView.bind {
        key = ServiceSettings.DIALOG_OPEN_KEY,
        -- A view bound to nil keeps its default, which is visible.
        transform = function(value)
          return value == true
        end,
      },
      fill_horizontal = 1,
    }
  )
  return section
end

---Builds the HEIC settings section for the dedicated export service.
---@param viewFactory any
---@param propertyTable table<string, any>
---@return table[]
function UI.sectionsForBottomOfDialog(viewFactory, propertyTable)
  return { UI.sectionForFilterInDialog(viewFactory, propertyTable) }
end

---Explains Lightroom's unavoidable TIFF filename preview.
---@param viewFactory any
---@param propertyTable table<string, any>
---@return table[]
function UI.sectionsForTopOfDialog(viewFactory, propertyTable)
  return {
    {
      title = LOC '$$$/LRExportHEIC/UI/OutputSection=HEIC Output',
      viewFactory:static_text {
        title = LOC(
          '$$$/LRExportHEIC/UI/ServiceDescription=The filename example below '
            .. 'may end in .tif because Lightroom renders an intermediate TIFF. '
            .. 'The exported file will end in .heic.'
        ),
        fill_horizontal = 1,
        width_in_chars = 72,
        height_in_lines = -1,
      },
    },
  }
end

---Shows the HEIC equivalent of Lightroom's "files already exist" prompt.
---@param existingPaths string[]
---@return string handling 'overwrite', 'skip', 'rename', or 'cancel'.
function UI.askCollision(existingPaths)
  local f = LrView.osFactory()
  local function finish(result)
    return function(button)
      LrDialogs.stopModalWithResult(button, result)
    end
  end
  local result = LrDialogs.presentModalDialog {
    title = LOC '$$$/LRExportHEIC/Collision/Title=Problem Exporting Files',
    contents = f:column {
      spacing = f:control_spacing(),
      f:static_text {
        title = LOC(
          '$$$/LRExportHEIC/Collision/Message=The following HEIC files '
            .. 'already exist.'
        ),
      },
      f:scrolled_view {
        width = 560,
        height = 160,
        f:static_text { title = table.concat(existingPaths, '\n') },
      },
      f:static_text {
        title = LOC(
          '$$$/LRExportHEIC/Collision/Question=Do you wish to overwrite the '
            .. 'existing files, skip the existing files, or rename the '
            .. 'exported files to avoid collision?'
        ),
        width_in_chars = 60,
        height_in_lines = -1,
      },
    },
    accessoryView = f:row {
      f:push_button {
        title = LOC '$$$/LRExportHEIC/Collision/Overwrite=Overwrite',
        action = finish('overwrite'),
      },
      f:push_button {
        title = LOC '$$$/LRExportHEIC/Collision/Skip=Skip',
        action = finish('skip'),
      },
    },
    actionVerb = LOC '$$$/LRExportHEIC/Collision/Rename=Use Unique Names',
  }
  if result == 'ok' then
    return 'rename'
  elseif result == 'overwrite' or result == 'skip' then
    return result
  end
  return 'cancel'
end

return UI
