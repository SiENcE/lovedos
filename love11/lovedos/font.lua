--
-- Fonts, a port of src/font.c. LÖVE renders the glyphs of TrueType fonts, but
-- their positions are calculated like in LoveDOS
--

local ffi = require("ffi")
local object = require("lovedos.object")
local blit = require("lovedos.blit")
local num, trunc, floor = object.num, object.trunc, math.floor
local newRasterizer = love.font.newRasterizer
local newFileData = love.filesystem.newFileData

local Font = object.class("Font")
local font = { Font = Font }


function font.newImage(width, height)
  -- The part of an Image needed for blitting
  return {
    width = width, height = height,
    data = ffi.new("uint8_t[?]", width * height),
    mask = ffi.new("uint8_t[?]", width * height),
  }
end


local function tables(ttf)
  -- Positions of the tables in a TrueType file, and a function reading 16 bit
  -- numbers
  local function u16(pos)
    local a, b = ttf:byte(pos + 1, pos + 2)
    return a * 256 + b
  end
  local function s16(pos)
    local v = u16(pos)
    return v >= 32768 and v - 65536 or v
  end
  local res = {}
  for i = 0, u16(4) - 1 do
    local pos = 12 + i * 16
    res[ttf:sub(pos + 1, pos + 4)] = u16(pos + 8) * 65536 + u16(pos + 10)
  end
  return res, u16, s16
end


function font.newTrueType(ttf, size)
  local pos, u16, s16 = tables(ttf)
  if not pos.head or not pos.hhea then error("could not load font", 0) end
  local scale = size / u16(pos.head + 18)
  local ascent, descent, gap = s16(pos.hhea + 4), s16(pos.hhea + 6), s16(pos.hhea + 8)
  local self = setmetatable({
    height = trunc((ascent - descent + gap) * scale + 0.5),
    ascent = trunc(ascent * scale + 0.5),
    descent = trunc(descent * scale - 0.5),
    lineHeight = 1,
    glyphs = {},
  }, Font)
  local rasterizer = newRasterizer(newFileData(ttf, "font.ttf"), size, "none")
  for c = 0, 127 do
    local glyph = rasterizer:getGlyphData(c)
    local w, h = glyph:getDimensions()
    local bx, by = glyph:getBearing()
    local img = font.newImage(w, h)
    local pixels = glyph:getString()      -- Luminance and alpha
    for i = 0, w * h - 1 do
      local on = pixels:byte(i * 2 + 2) > 127
      img.data[i], img.mask[i] = on and 1 or 0, on and 0 or 255
    end
    self.glyphs[c] = { image = img, x = bx, y = self.ascent - by, advance = glyph:getAdvance() }
  end
  return self
end


function font.newImageFont(img, glyphs, spacing)
  -- The glyphs are separated by columns whose top pixel has the color of the
  -- image's top left pixel. Characters which aren't ASCII skip their glyph
  local w, h, spacer = img.width, img.height, img.data[0]
  local self = setmetatable({
    height = h, ascent = h, descent = 0, lineHeight = 1, colored = true, glyphs = {},
  }, Font)
  local empty = { image = font.newImage(0, 0), x = 0, y = 0, advance = 0 }
  for c = 0, 127 do self.glyphs[c] = empty end
  local x, p = 0, 1
  while p <= #glyphs do
    local c = glyphs:byte(p)
    p = p + (c >= 0xf0 and 4 or c >= 0xe0 and 3 or c >= 0xc0 and 2 or 1)
    while x < w and img.data[x] == spacer do x = x + 1 end
    local start = x
    while x < w and img.data[x] ~= spacer do x = x + 1 end
    if start == x then break end
    if c < 128 then
      local glyph = font.newImage(x - start, h)
      for gy = 0, h - 1 do
        for gx = 0, x - start - 1 do
          local v, m = img.data[start + gx + gy * w], img.mask[start + gx + gy * w]
          local i = gx + gy * (x - start)
          if v == spacer then v, m = 0, 255 end
          glyph.data[i], glyph.mask[i] = v, m
        end
      end
      self.glyphs[c] = { image = glyph, x = 0, y = 0, advance = x - start + spacing }
    end
  end
  return self
end


local function lineSpacing(self)
  return trunc(self.height * self.lineHeight + 0.5)
end


local function width(self, str)
  -- Of the widest line
  local w, max = 0, 0
  for i = 1, #str do
    local c = str:byte(i)
    if c == 10 then
      w = 0
    else
      w = w + self.glyphs[c % 128].advance
      if w > max then max = w end
    end
  end
  return max
end


local function forGlyphs(self, str, x, y, f)
  local cx = x
  for i = 1, #str do
    local c = str:byte(i)
    if c == 10 then
      cx, y = x, y + lineSpacing(self)
    else
      local glyph = self.glyphs[c % 128]
      f(glyph.image, cx + glyph.x, y + glyph.y)
      cx = cx + glyph.advance
    end
  end
end


function font.draw(self, dst, str, x, y)
  local mode = self.colored and "normal" or "color"
  forGlyphs(self, str, x, y, function(img, gx, gy)
    blit.draw(dst, img, gx, gy, 0, 0, img.width, img.height, false, mode)
  end)
end


function font.measure(self, str, x, y, box)
  -- Grows box = { x0, y0, x1, y1, width, height } to include the text
  forGlyphs(self, str, x, y, function(img, gx, gy)
    if img.width > 0 and img.height > 0 then
      box[1], box[2] = math.min(box[1], gx), math.min(box[2], gy)
      box[3], box[4] = math.max(box[3], gx + img.width), math.max(box[4], gy + img.height)
    end
  end)
  local _, lines = str:gsub("\n", "")
  box[5] = math.max(box[5], x + width(self, str))
  box[6] = math.max(box[6], y + lines * lineSpacing(self) + self.height)
end


local function wrap(self, str, limit, callback)
  -- Breaks the string into lines no wider than `limit`, splitting at spaces;
  -- wider words get a line of their own. Calls callback(line, width, last) and
  -- returns the width of the widest line
  local p, max = 1, 0
  while true do
    local pend = str:find("\n", p, true) or #str + 1
    local first, last, q, w = p, p, p, 0        -- `last` is exclusive
    while q < pend do
      local ws = q
      while ws < pend and str:byte(ws) == 32 do ws = ws + 1 end
      if ws == pend then break end
      local we = ws
      while we < pend and str:byte(we) ~= 32 do we = we + 1 end
      -- Including the spaces since the end of the line
      local word = width(self, str:sub(last, we - 1))
      if last ~= first and w + word > limit then
        callback(str:sub(first, last - 1), w, false)
        max = math.max(max, w)
        first = ws
        w = width(self, str:sub(ws, we - 1))
      else
        w = w + word
      end
      last, q = we, we
    end
    callback(str:sub(first, last - 1), w, true)
    max = math.max(max, w)
    if pend > #str then return max end
    p = pend + 1
  end
end


function font.layout(self, str, x, y, limit, align, callback)
  -- Calls callback(text, x, y) for each part of the text; `limit` is nil if it
  -- isn't wrapped
  if not limit then return callback(str, x, y) end
  wrap(self, str, limit, function(line, w, last)
    if align == "justify" and not last then
      -- Spread the remaining space over the gaps between words
      local gaps, extra, i, cx = 0, limit - w, 0, x
      for _ in line:gmatch("[^ ] ") do gaps = gaps + 1 end
      for spaces, word in line:gmatch("( *)([^ ]*)") do
        if #spaces > 0 then
          cx = cx + width(self, spaces)
          if i > 0 and gaps > 0 and #word > 0 then
            cx = cx + trunc(extra / gaps) + (i - 1 < extra % gaps and 1 or 0)
          end
        end
        if #word > 0 then
          i = i + 1
          callback(word, cx, y)
          cx = cx + width(self, word)
        end
      end
    elseif #line > 0 then
      local offset = align == "center" and trunc((limit - w) / 2) or
                     align == "right" and limit - w or 0
      callback(line, x + offset, y)
    end
    y = y + lineSpacing(self)
  end)
end


function Font:getWidth(str)
  if type(str) ~= "string" and type(str) ~= "number" then
    error("bad argument #1 to 'getWidth' (string expected)", 2)
  end
  return width(self, tostring(str))
end

function Font:getWrap(str, limit)
  local lines = {}
  local w = wrap(self, tostring(str), trunc(num(limit, 2)), function(line)
    lines[#lines + 1] = line
  end)
  return w, lines
end

function Font:getHeight() return self.height end
function Font:getAscent() return self.ascent end
function Font:getDescent() return self.descent end
Font.getBaseline = Font.getAscent
function Font:getLineHeight() return self.lineHeight end
function Font:setLineHeight(h) self.lineHeight = num(h, 1) end

function Font:hasGlyphs(...)
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    local codes = type(v) == "number" and { v } or { tostring(v):byte(1, -1) }
    for _, c in ipairs(codes) do
      if c < 0 or c > 127 or self.colored and self.glyphs[c].advance == 0 then return false end
    end
  end
  return true
end


return font
