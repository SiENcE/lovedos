--
-- The palette of 255 colors, a port of src/palette.c
--

local ffi = require("ffi")
local bit = require("bit")

local palette = {
  count = 1,                          -- Colors in use; 0 is transparent
  rgb = ffi.new("uint8_t[768]"),
  rgba = ffi.new("uint32_t[256]"),    -- As stored in an ImageData
}
local map = {}

palette.rgba[0] = 0xff000000          -- The VGA shows it as black


function palette.colorToIdx(r, g, b)
  -- Returns the index of the color, which is added if it is new, or nil if
  -- there are too many colors
  local key = r + g * 256 + b * 65536
  local idx = map[key]
  if idx then return idx end
  idx = palette.count
  if idx >= 256 then return nil end
  palette.count = idx + 1
  palette.rgb[idx * 3], palette.rgb[idx * 3 + 1], palette.rgb[idx * 3 + 2] = r, g, b
  palette.rgba[idx] = 0xff000000 + key
  map[key] = idx
  return idx
end


function palette.idxToColor(idx)
  local rgb = palette.rgb
  return rgb[idx * 3], rgb[idx * 3 + 1], rgb[idx * 3 + 2]
end


return palette
