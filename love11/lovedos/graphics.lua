--
-- love.graphics, a port of src/modules/l_graphics.c, l_image.c, l_quad.c,
-- l_spritebatch.c and l_text.c. Everything is drawn into an array of 320x200
-- palette indices, which present() shows with LÖVE's own love.graphics.
--
-- The functions which LoveDOS implements in Lua (src/embed/graphics.lua) are
-- added by main.lua.
--

local ffi = require("ffi")
local bit = require("bit")
local object = require("lovedos.object")
local palette = require("lovedos.palette")
local blit = require("lovedos.blit")
local font = require("lovedos.font")
local num, trunc, check, option = object.num, object.trunc, object.check, object.option
local floor, sqrt, abs = math.floor, math.sqrt, math.abs

-- LÖVE's own functions, before they are replaced
local real = love.graphics
local realNewImageData = love.image.newImageData
local vsync = { get = love.window.getVSync, set = love.window.setVSync }

local WIDTH, HEIGHT = 320, 200
local g = {}
local graphics = { api = g, aspect = 1, isLove11 = false }


------------------------------------------------------------------------ Colors

local colorMax = 255

function graphics.setCompatibility(major)
  -- LÖVE 11 uses colors from 0 to 1 and sprite batch ids starting at 1
  graphics.isLove11 = major >= 11
  colorMax = graphics.isLove11 and 1 or 255
end


local function toByte(v)
  return math.max(0, math.min(255, trunc(v * 255 / colorMax + 0.5)))
end


local function checkColor(i, default, r, gg, b)
  -- Returns the index and the 8 bit values of a color given as three numbers
  -- or a table, or `default` if there is none
  if r == nil and default then
    r, gg, b = default[1], default[2], default[3]
  else
    if type(r) == "table" then
      r, gg, b = r[1], r[2], r[3]
      if not (tonumber(r) and tonumber(gg) and tonumber(b)) then
        error(("bad argument #%d (expected a table of three or four numbers)"):format(i), 3)
      end
    end
    r, gg, b = toByte(num(r, i)), toByte(num(gg, i + 1)), toByte(num(b, i + 2))
  end
  local idx = palette.colorToIdx(r, gg, b)
  if not idx then error("color palette exhausted: use fewer unique colors", 3) end
  return idx, r, gg, b
end
graphics.checkColor = checkColor


local function pushColor(r, gg, b)
  if colorMax == 255 then return r, gg, b, 255 end
  return r / 255, gg / 255, b / 255, 1
end


------------------------------------------------------------------------ Images

local Image = object.class("Image", "Canvas", "ImageData", "CompressedImageData",
                           "Texture", "Drawable", "Data")
graphics.Image = Image


local function newImage(width, height)
  return setmetatable(font.newImage(width, height), Image)
end


local function fromImageData(id)
  -- Converts an ImageData of LÖVE. Transparent pixels take up a color of the
  -- palette, too
  local w, h = id:getDimensions()
  local img = newImage(w, h)
  local bytes = id:getFormat() == "rgba8" and ffi.cast("uint8_t*", id:getFFIPointer())
  for i = 0, w * h - 1 do
    local r, gg, b, a
    if bytes then
      r, gg, b, a = bytes[i * 4], bytes[i * 4 + 1], bytes[i * 4 + 2], bytes[i * 4 + 3]
    else
      r, gg, b, a = id:getPixel(i % w, floor(i / w))
      r, gg, b, a = floor(r * 255), floor(gg * 255), floor(b * 255), floor(a * 255)
    end
    local idx = palette.colorToIdx(r, gg, b)
    if not idx then error("color palette exhausted: use fewer unique colors", 3) end
    if a < 127 then idx = 0 end
    img.data[i], img.mask[i] = idx, idx == 0 and 255 or 0
  end
  return img
end


function g.newImage(source)
  if object.is(source, Image) then
    local img = newImage(source.width, source.height)
    ffi.copy(img.data, source.data, img.width * img.height)
    ffi.copy(img.mask, source.mask, img.width * img.height)
    return img
  end
  if type(source) ~= "string" and type(source) ~= "userdata" then
    error("bad argument #1 to 'newImage' (Image expected, got " .. type(source) .. ")", 2)
  end
  return fromImageData(realNewImageData(source))
end


function g.newCanvas(width, height)
  width, height = trunc(num(width, 1, WIDTH)), trunc(num(height, 2, HEIGHT))
  if width <= 0 then error("bad argument #1 (width must be larger than 0)", 2) end
  if height <= 0 then error("bad argument #2 (height must be larger than 0)", 2) end
  return newImage(width, height)
end


function Image:getDimensions() return self.width, self.height end
function Image:getWidth() return self.width end
function Image:getHeight() return self.height end


function Image:getPixel(x, y)
  -- Returns nil if it is transparent or outside of the image
  x, y = trunc(num(x, 1)), trunc(num(y, 2))
  if x < 0 or x >= self.width or y < 0 or y >= self.height then return nil end
  local idx = self.data[x + y * self.width]
  if idx == 0 then return nil end
  return pushColor(palette.idxToColor(idx))
end


function Image:setPixel(x, y, r, gg, b)
  x, y = trunc(num(x, 1)), trunc(num(y, 2))
  local idx = r ~= nil and checkColor(3, nil, r, gg, b) or 0
  if x < 0 or x >= self.width or y < 0 or y >= self.height then return end
  self.data[x + y * self.width] = idx
  self.mask[x + y * self.width] = idx == 0 and 255 or 0
end


function Image:paste(src, dx, dy, sx, sy, sw, sh)
  check(src, Image, 1)
  dx, dy = trunc(num(dx, 2)), trunc(num(dy, 3))
  sx, sy = trunc(num(sx, 4, 0)), trunc(num(sy, 5, 0))
  sw, sh = trunc(num(sw, 6, src.width)), trunc(num(sh, 7, src.height))
  if sx < 0 then sw, dx, sx = sw + sx, dx - sx, 0 end
  if sy < 0 then sh, dy, sy = sh + sy, dy - sy, 0 end
  if dx < 0 then sw, sx, dx = sw + dx, sx - dx, 0 end
  if dy < 0 then sh, sy, dy = sh + dy, sy - dy, 0 end
  sw = math.min(sw, src.width - sx, self.width - dx)
  sh = math.min(sh, src.height - sy, self.height - dy)
  if sw <= 0 then return end
  for y = 0, sh - 1 do
    local si, di = sx + (sy + y) * src.width, dx + (dy + y) * self.width
    ffi.copy(self.data + di, src.data + si, sw)
    ffi.copy(self.mask + di, src.mask + si, sw)
  end
end


local function toImageData(self)
  local id = realNewImageData(self.width, self.height)
  local out = ffi.cast("uint32_t*", id:getFFIPointer())
  for i = 0, self.width * self.height - 1 do
    local idx = self.data[i]
    out[i] = idx == 0 and 0 or palette.rgba[idx]
  end
  return id
end


function Image:_encode(format)
  option(format, 1, { png = true, tga = true, bmp = true })
  if format ~= "bmp" then return toImageData(self):encode(format):getString() end
  -- LÖVE can't write these
  local function u32(n)
    return string.char(n % 256, floor(n / 256) % 256, floor(n / 65536) % 256, floor(n / 16777216))
  end
  local rows, pad = {}, ("\0"):rep(-self.width * 3 % 4)
  for y = self.height - 1, 0, -1 do
    for x = 0, self.width - 1 do
      local r, gg, b = palette.idxToColor(self.data[x + y * self.width])
      rows[#rows + 1] = string.char(b, gg, r)
    end
    rows[#rows + 1] = pad
  end
  local pixels = table.concat(rows)
  return "BM" .. u32(54 + #pixels) .. u32(0) .. u32(54) .. u32(40) .. u32(self.width) ..
         u32(self.height) .. "\1\0\24\0" .. u32(0) .. u32(#pixels) .. ("\0"):rep(16) .. pixels
end


------------------------------------------------------------------------- State

local screen = newImage(WIDTH, HEIGHT)
local canvas = screen
local defaultFont, currentFont
local color, colorRGB = 0, { 255, 255, 255 }
local background, backgroundRGB = 0, { 0, 0, 0 }
local lineWidth, pointSize = 1, 1
local tx, ty = 0, 0                   -- The transformation is a translation only
local stack = {}
local scissor

function object.isUsed(obj)
  return obj == screen or obj == canvas or obj == currentFont or obj == defaultFont
end

function graphics.getCanvas() return canvas end

function g.getDimensions() return WIDTH, HEIGHT end
function g.getWidth() return WIDTH end
function g.getHeight() return HEIGHT end
function g._getScreen() return screen end
function g._getTranslation() return tx, ty end
function g._getVSync() return vsync.get() ~= 0 end
function g._setVSync(enable) vsync.set(enable and 1 or 0) end

function g.getColor() return pushColor(unpack(colorRGB)) end
function g.setColor(...)
  local idx, r, gg, b = checkColor(1, { 255, 255, 255 }, ...)
  color, colorRGB, blit.color = idx, { r, gg, b }, idx
end

function g.getBackgroundColor() return pushColor(unpack(backgroundRGB)) end
function g.setBackgroundColor(...)
  local idx, r, gg, b = checkColor(1, { 0, 0, 0 }, ...)
  background, backgroundRGB = idx, { r, gg, b }
end

local blendModes = { normal = true, fast = true, ["and"] = true, ["or"] = true, color = true }
function g.getBlendMode() return blit.mode end
function g.setBlendMode(mode) blit.mode = option(mode, 1, blendModes, "normal") end

function g.getFont() return currentFont end
function g.setFont(f)
  currentFont = f == nil and defaultFont or check(f, font.Font, 1)
end

function g.getCanvas() return canvas end
function g.setCanvas(c)
  canvas = c == nil and screen or check(c, Image, 1)
end

function g.setLineWidth(w)
  w = num(w, 1)
  if not (w > 0) then error("line width must be larger than 0", 2) end
  lineWidth = w
end
function g.getLineWidth() return lineWidth end

function g.setPointSize(s)
  s = num(s, 1)
  if not (s > 0) then error("point size must be larger than 0", 2) end
  pointSize = s
end
function g.getPointSize() return pointSize end

function g.getStackDepth() return #stack end
function g.push(kind)
  option(kind, 1, { transform = true }, "transform")
  if #stack == 64 then error("maximum stack depth reached (more pushes than pops?)", 2) end
  stack[#stack + 1] = { tx, ty }
end
function g.pop()
  if #stack == 0 then error("minimum stack depth reached (more pops than pushes?)", 2) end
  local t = table.remove(stack)
  tx, ty = t[1], t[2]
end
function g.origin() tx, ty = 0, 0 end
function g.translate(x, y) tx, ty = tx + num(x, 1), ty + num(y, 2) end

local function setClip(x, y, x1, y1)
  scissor = x and { x, y, x1 - x, y1 - y }
  blit.x0, blit.y0 = x or -math.huge, y or -math.huge
  blit.x1, blit.y1 = x1 or math.huge, y1 or math.huge
end

function g.setScissor(x, y, w, h)
  if x == nil then return setClip() end
  x, y, w, h = trunc(num(x, 1)), trunc(num(y, 2)), trunc(num(w, 3)), trunc(num(h, 4))
  if w < 0 or h < 0 then error("scissor width and height must not be negative", 2) end
  setClip(x, y, x + w, y + h)
end

function g.intersectScissor(x, y, w, h)
  x, y = trunc(num(x, 1)), trunc(num(y, 2))
  local x1, y1 = x + trunc(num(w, 3)), y + trunc(num(h, 4))
  if scissor then
    x, y = math.max(x, blit.x0), math.max(y, blit.y0)
    x1, y1 = math.min(x1, blit.x1), math.min(y1, blit.y1)
  end
  setClip(x, y, math.max(x, x1), math.max(y, y1))
end

function g.getScissor()
  if scissor then return unpack(scissor) end
end

function g.reset()
  g.setBackgroundColor()
  g.setColor()
  g.setBlendMode()
  g.setFont()
  g.setCanvas()
  g.setScissor()
  g.origin()
end


------------------------------------------------------------------------ Shapes

local function toX(x) return floor(x + tx) end
local function toY(y) return floor(y + ty) end


local function plot(x, y)
  local x0, y0, x1, y1 = blit.getClip(canvas)
  if x >= x0 and x < x1 and y >= y0 and y < y1 then
    canvas.data[x + y * canvas.width] = color
  end
end


local function hline(xa, xb, y)
  -- From xa to xb (exclusive)
  local x0, y0, x1, y1 = blit.getClip(canvas)
  if y < y0 or y >= y1 then return end
  xa, xb = math.max(xa, x0), math.min(xb, x1)
  if xa < xb then ffi.fill(canvas.data + xa + y * canvas.width, xb - xa, color) end
end


local function isFill(mode)
  return option(mode, 1, { fill = true, line = true }) == "fill"
end


function g.clear(...)
  local idx = checkColor(1, backgroundRGB, ...)
  local old = color
  color = idx
  for y = 0, canvas.height - 1 do hline(0, canvas.width, y) end
  color = old
end


local function getNumbers(...)
  -- Reads numbers, or a table of numbers or of {x, y} tables
  local v = {}
  if type(...) == "table" then
    for _, e in ipairs((...)) do
      if type(e) == "table" then
        v[#v + 1] = num(e[1], 1)
        v[#v + 1] = num(e[2], 2)
      else
        if not tonumber(e) then error("expected numbers or {x, y} tables", 3) end
        v[#v + 1] = tonumber(e)
      end
    end
  else
    for i = 1, select("#", ...) do v[i] = num(select(i, ...), i) end
  end
  if #v % 2 == 1 then
    error("number of vertex components must be a multiple of two", 3)
  end
  return v
end


local function drawPoint(x, y)
  -- Points larger than a pixel are squares centered on the point
  if pointSize <= 1 then return plot(toX(x), toY(y)) end
  local s = trunc(pointSize + 0.5)
  local x0, y0 = toX(x - s / 2), toY(y - s / 2)
  for i = 0, s - 1 do hline(x0, x0 + s, y0 + i) end
end

function g.point(x, y) drawPoint(num(x, 1), num(y, 2)) end

function g.points(...)
  local v = getNumbers(...)
  for i = 1, #v, 2 do drawPoint(v[i], v[i + 1]) end
end


local function drawLine(x0, y0, x1, y1)
  -- Bresenham's algorithm; the last pixel isn't drawn
  local steep = abs(y1 - y0) > abs(x1 - x0)
  if steep then x0, y0, x1, y1 = y0, x0, y1, x1 end
  if x0 > x1 then x0, x1, y0, y1 = x1, x0, y1, y0 end
  local deltax, deltay = x1 - x0, abs(y1 - y0)
  local err, ystep, y = floor(deltax / 2), y0 < y1 and 1 or -1, y0
  for x = x0, x1 - 1 do
    if steep then plot(y, x) else plot(x, y) end
    err = err - deltay
    if err < 0 then y, err = y + ystep, err + deltax end
  end
end


local function fillPolygon(v)
  -- Scanline fill using the even-odd rule, sampling the pixels' centres. The
  -- positions of the edges are 16.16 fixed point
  local edges, n = {}, #v / 2
  local x0, y0, x1, y1 = blit.getClip(canvas)
  local minrow, maxrow = math.huge, -math.huge
  for i = 0, n - 1 do
    local k = (i + 1) % n
    local ax, ay = v[i * 2 + 1] + tx, v[i * 2 + 2] + ty
    local bx, by = v[k * 2 + 1] + tx, v[k * 2 + 2] + ty
    if ay > by then ax, ay, bx, by = bx, by, ax, ay end
    local row, last = math.ceil(ay - 0.5), math.ceil(by - 0.5)
    if ay ~= by and row < last then
      local slope = (bx - ax) / (by - ay)
      edges[#edges + 1] = { row = row, last = last, dx = trunc(slope * 65536),
                            x = trunc((ax + (row + 0.5 - ay) * slope) * 65536) }
      minrow, maxrow = math.min(minrow, row), math.max(maxrow, last)
    end
  end
  for y = math.max(minrow, y0), math.min(maxrow, y1) - 1 do
    local xs = {}
    for _, e in ipairs(edges) do
      if y >= e.row and y < e.last then xs[#xs + 1] = e.x + (y - e.row) * e.dx end
    end
    table.sort(xs)
    for i = 1, #xs - 1, 2 do
      hline(floor((xs[i] + 0x7fff) / 65536), floor((xs[i + 1] + 0x7fff) / 65536), y)
    end
  end
end


local function fillRing(cx, cy, rxo, ryo, rxi, ryi)
  -- Fills the area between two ellipses, or the outer one if the inner radii
  -- are <= 0
  for y = toY(cy - ryo), toY(cy + ryo) do
    local dy = y + 0.5 - (cy + ty)
    local t = 1 - dy * dy / (ryo * ryo)
    if t >= 0 then
      local xo, xi = rxo * sqrt(t), -1
      if rxi > 0 and ryi > 0 then
        t = 1 - dy * dy / (ryi * ryi)
        if t > 0 then xi = rxi * sqrt(t) end
      end
      if xi < 0 then
        hline(toX(cx - xo + 0.5), toX(cx + xo + 0.5), y)
      else
        hline(toX(cx - xo + 0.5), toX(cx - xi + 0.5), y)
        hline(toX(cx + xi + 0.5), toX(cx + xo + 0.5), y)
      end
    end
  end
end


local function thickSegment(x0, y0, x1, y1)
  local dx, dy = x1 - x0, y1 - y0
  local len = sqrt(dx * dx + dy * dy)
  if len == 0 then return end
  local nx, ny = -dy / len * lineWidth / 2, dx / len * lineWidth / 2
  fillPolygon { x0 + nx, y0 + ny, x1 + nx, y1 + ny, x1 - nx, y1 - ny, x0 - nx, y0 - ny }
end


local function drawPolyline(v, closed)
  local n = #v
  if lineWidth > 1 then
    -- A rectangle per segment, with round joins
    local r = lineWidth / 2
    for i = 1, n - 3, 2 do
      thickSegment(v[i], v[i + 1], v[i + 2], v[i + 3])
      if i > 1 or closed then fillRing(v[i], v[i + 1], r, r, 0, 0) end
    end
    if closed and n >= 4 then
      thickSegment(v[n - 1], v[n], v[1], v[2])
      fillRing(v[n - 1], v[n], r, r, 0, 0)
    end
    return
  end
  for i = 1, n - 3, 2 do
    drawLine(toX(v[i]), toY(v[i + 1]), toX(v[i + 2]), toY(v[i + 3]))
  end
  if closed and n >= 4 then drawLine(toX(v[n - 1]), toY(v[n]), toX(v[1]), toY(v[2])) end
end


function g.line(...)
  local v = getNumbers(...)
  if #v < 4 then error("need at least two vertices to draw a line", 2) end
  drawPolyline(v, false)
end


function g.polygon(mode, ...)
  local fill, v = isFill(mode), getNumbers(...)
  if #v < 6 then error("need at least three vertices to draw a polygon", 2) end
  if fill then fillPolygon(v) else drawPolyline(v, true) end
end


function g.rectangle(mode, x, y, w, h)
  local fill = isFill(mode)
  x, y, w, h = num(x, 2), num(y, 3), num(w, 4), num(h, 5)
  local x0, y0, x1, y1 = toX(x), toY(y), toX(x + w), toY(y + h)
  if x1 < x0 then x0, x1 = x1, x0 end
  if y1 < y0 then y0, y1 = y1, y0 end
  if x0 == x1 or y0 == y1 then return end
  if fill then
    for row = math.max(y0, 0), math.min(y1, canvas.height) - 1 do hline(x0, x1, row) end
  elseif lineWidth > 1 then
    -- A wide outline is centered on the rectangle's edges
    local s = trunc(lineWidth + 0.5)
    local a = floor(s / 2)
    local b = s - a
    for row = y0 - a, y0 + b - 1 do hline(x0 - a, x1 + a, row) end
    for row = y1 - b, y1 + a - 1 do hline(x0 - a, x1 + a, row) end
    for row = y0 + b, y1 - b - 1 do
      hline(x0 - a, x0 + b, row)
      hline(x1 - b, x1 + a, row)
    end
  else
    hline(x0, x1, y0)
    hline(x0, x1, y1 - 1)
    for row = y0 + 1, y1 - 2 do
      plot(x0, row)
      plot(x1 - 1, row)
    end
  end
end


function g.circle(mode, cx, cy, radius)
  local fill = isFill(mode)
  cx, cy, radius = num(cx, 2), num(cy, 3), trunc(num(radius, 4))
  if not fill and lineWidth > 1 then
    local w = lineWidth / 2
    return fillRing(cx, cy, radius + w, radius + w, radius - w, radius - w)
  end
  local x, y, dx, dy = toX(cx), toY(cy), radius, 0
  local err = 1 - dx
  while dx >= dy do
    if fill then
      hline(x - dx, x + dx, y + dy)
      hline(x - dx, x + dx, y - dy)
      hline(x - dy, x + dy, y + dx)
      hline(x - dy, x + dy, y - dx)
    else
      for sx = -1, 1, 2 do
        for sy = -1, 1, 2 do
          plot(x + dx * sx, y + dy * sy)
          plot(x + dy * sx, y + dx * sy)
        end
      end
    end
    dy = dy + 1
    if err < 0 then
      err = err + 2 * dy + 1
    else
      dx = dx - 1
      err = err + 2 * (dy - dx + 1)
    end
  end
end


function g.ellipse(mode, cx, cy, rx, ry)
  -- Midpoint algorithm; the decision variables are scaled by 4
  local fill = isFill(mode)
  cx, cy = num(cx, 2), num(cy, 3)
  rx = abs(trunc(num(rx, 4)))
  ry = abs(trunc(num(ry, 5, rx)))
  if not fill and lineWidth > 1 then
    local w = lineWidth / 2
    return fillRing(cx, cy, rx + w, ry + w, rx - w, ry - w)
  end
  cx, cy = toX(cx), toY(cy)
  if rx == 0 or ry == 0 then
    for i = -ry, ry do hline(cx - rx, cx + rx + 1, cy + i) end
    return
  end
  local function points(x, y)
    if fill then
      hline(cx - x, cx + x + 1, cy + y)
      if y ~= 0 then hline(cx - x, cx + x + 1, cy - y) end
    else
      plot(cx + x, cy + y) plot(cx - x, cy + y)
      plot(cx + x, cy - y) plot(cx - x, cy - y)
    end
  end
  local a2, b2 = rx * rx, ry * ry
  local x, y, dx, dy = 0, ry, 0, 2 * a2 * ry
  -- Slope > -1
  local d = 4 * b2 - 4 * a2 * ry + a2
  while dx < dy do
    if d < 0 then
      if not fill then points(x, y) end
      x, dx = x + 1, dx + 2 * b2
      d = d + 4 * (dx + b2)
    else
      points(x, y)
      x, y, dx, dy = x + 1, y - 1, dx + 2 * b2, dy - 2 * a2
      d = d + 4 * (dx - dy + b2)
    end
  end
  -- Slope < -1
  d = b2 * (2 * x + 1) * (2 * x + 1) + 4 * a2 * (y - 1) * (y - 1) - 4 * a2 * b2
  while y >= 0 do
    points(x, y)
    y, dy = y - 1, dy - 2 * a2
    if d > 0 then
      d = d + 4 * (a2 - dy)
    else
      x, dx = x + 1, dx + 2 * b2
      d = d + 4 * (dx - dy + a2)
    end
  end
end


-------------------------------------------------------------------------- Text

local aligns = { left = true, center = true, right = true, justify = true }

function g.print(text, x, y)
  if text == nil then error("bad argument #1 to 'print' (value expected)", 2) end
  font.draw(currentFont, canvas, tostring(text), toX(num(x, 2, 0)), toY(num(y, 3, 0)))
end


function g.printf(text, x, y, limit, align)
  if text == nil then error("bad argument #1 to 'printf' (value expected)", 2) end
  x, y, limit = toX(num(x, 2)), toY(num(y, 3)), math.max(0, trunc(num(limit, 4)))
  align = option(align, 5, aligns, "left")
  font.layout(currentFont, tostring(text), x, y, limit, align, function(str, px, py)
    font.draw(currentFont, canvas, str, px, py)
  end)
end


function g.newFont(filename, size)
  if size == nil then
    return font.newTrueType(graphics.defaultTTF, trunc(num(filename, 1, 8)))
  end
  local ttf = love.filesystem.read(filename)
  if not ttf then error("could not open font file", 2) end
  return font.newTrueType(ttf, trunc(num(size, 2)))
end


function g.setNewFont(...)
  local f = g.newFont(...)
  g.setFont(f)
  return f
end


function g.newImageFont(img, glyphs, spacing)
  if type(img) == "string" then img = g.newImage(img) end
  check(img, Image, 1)
  if type(glyphs) ~= "string" then error("bad argument #2 (string expected)", 2) end
  return font.newImageFont(img, glyphs, trunc(num(spacing, 3, 0)))
end


-- A Text is rendered once into an image, which is drawn in the current color
local Text = object.class("Text", "Drawable")

local function checkText(v)
  -- LÖVE 11's colored text can't have different colors in 256 colors
  if type(v) == "table" then
    local parts = {}
    for _, part in ipairs(v) do
      if type(part) == "string" then parts[#parts + 1] = part end
    end
    return table.concat(parts)
  end
  if type(v) ~= "string" and type(v) ~= "number" then
    error("bad argument #1 (string expected, got " .. type(v) .. ")", 3)
  end
  return tostring(v)
end

local function render(self)
  if not self.dirty then return end
  self.dirty, self.image = false, nil
  local box = { math.huge, math.huge, -math.huge, -math.huge, 0, 0 }
  local function forSpans(f)
    for _, s in ipairs(self.segments) do
      font.layout(self.font, s.text, s.x, s.y, s.limit, s.align, f)
    end
  end
  forSpans(function(str, x, y) font.measure(self.font, str, x, y, box) end)
  self.width, self.height = box[5], box[6]
  if box[1] >= box[3] or box[2] >= box[4] then return end
  local img = font.newImage(box[3] - box[1], box[4] - box[2])
  local old = { blit.x0, blit.y0, blit.x1, blit.y1, blit.color }
  blit.x0, blit.y0, blit.x1, blit.y1 = -math.huge, -math.huge, math.huge, math.huge
  blit.color = 1
  forSpans(function(str, x, y) font.draw(self.font, img, str, x - box[1], y - box[2]) end)
  blit.x0, blit.y0, blit.x1, blit.y1, blit.color = unpack(old)
  for i = 0, img.width * img.height - 1 do img.mask[i] = img.data[i] == 0 and 255 or 0 end
  self.image, self.ox, self.oy = img, box[1], box[2]
end

function g.newText(f, text)
  local self = setmetatable({ font = check(f, font.Font, 1), segments = {}, dirty = true }, Text)
  if text ~= nil then self:set(text) end
  return self
end

function Text:clear() self.segments, self.dirty = {}, true end

local function addSegment(self, text, x, y, limit, align)
  self.segments[#self.segments + 1] = {
    text = text, x = floor(x), y = floor(y), limit = limit, align = align,
  }
  self.dirty = true
  return #self.segments
end

function Text:set(text)
  text = text ~= nil and checkText(text)
  self:clear()
  if text then addSegment(self, text, 0, 0) end
end
function Text:setf(text, limit, align)
  text, limit = checkText(text), math.max(0, trunc(num(limit, 2)))
  align = option(align, 3, aligns, "left")
  self:clear()
  addSegment(self, text, 0, 0, limit, align)
end
function Text:add(text, x, y)
  return addSegment(self, checkText(text), num(x, 2, 0), num(y, 3, 0))
end
function Text:addf(text, limit, align, x, y)
  return addSegment(self, checkText(text), num(x, 4, 0), num(y, 5, 0),
                    math.max(0, trunc(num(limit, 2))), option(align, 3, aligns))
end
function Text:setFont(f) self.font, self.dirty = check(f, font.Font, 1), true end
function Text:getFont() return self.font end
function Text:getWidth() render(self) return self.width end
function Text:getHeight() render(self) return self.height end
function Text:getDimensions() render(self) return self.width, self.height end


---------------------------------------------------------------- Drawing images

local Quad = object.class("Quad")

function Quad:setViewport(x, y, w, h)
  self.x, self.y, self.width, self.height = num(x, 1), num(y, 2), num(w, 3), num(h, 4)
end
function Quad:getViewport() return self.x, self.y, self.width, self.height end

function g.newQuad(...)
  local quad = setmetatable({}, Quad)
  quad:setViewport(...)
  return quad
end


local function drawImage(img, sx, sy, sw, sh, offx, offy, mode, x, y, r, scalex, scaley, ox, oy)
  -- `offx`, `offy` is the position of the image within a Text
  x, y = num(x, 2, 0) + tx, num(y, 3, 0) + ty
  sx, sy, sw, sh = trunc(sx), trunc(sy), trunc(sw), trunc(sh)
  if r == nil or type(r) == "boolean" then
    -- Not transformed, or flipped as in older versions of LoveDOS
    if scalex == nil and scaley == nil and ox == nil and oy == nil or r ~= nil then
      return blit.draw(canvas, img, floor(x + offx), floor(y + offy), sx, sy, sw, sh, r, mode)
    end
  end
  r, scalex = num(r, 4, 0), num(scalex, 5, 1)
  scaley = num(scaley, 6, scalex)
  ox, oy = num(ox, 7, 0) - offx, num(oy, 8, 0) - offy
  if r == 0 and scaley == 1 and (scalex == 1 or scalex == -1) then
    blit.draw(canvas, img, floor(scalex < 0 and x + ox - sw or x - ox), floor(y - oy),
              sx, sy, sw, sh, scalex < 0, mode)
  else
    blit.drawTransformed(canvas, img, sx, sy, sw, sh, x, y, r, scalex, scaley, ox, oy, mode)
  end
end


local SpriteBatch = object.class("SpriteBatch", "Drawable")

function g.newSpriteBatch(img, max)
  return setmetatable({
    image = check(img, Image, 1), sprites = {}, size = math.max(1, trunc(num(max, 2, 1000))),
  }, SpriteBatch)
end

local function readSprite(self, quad, x, y, r, sx, sy, ox, oy)
  if quad ~= nil and type(quad) ~= "number" then
    check(quad, Quad, 1)
  else
    quad, x, y, r, sx, sy, ox, oy = nil, quad, x, y, r, sx, sy, ox
  end
  sx = num(sx, 5, 1)
  return {
    trunc(quad and quad.x or 0), trunc(quad and quad.y or 0),
    trunc(quad and quad.width or self.image.width),
    trunc(quad and quad.height or self.image.height),
    num(x, 2, 0), num(y, 3, 0), num(r, 4, 0), sx, num(sy, 6, sx), num(ox, 7, 0), num(oy, 8, 0),
  }
end

function SpriteBatch:add(...)
  self.sprites[#self.sprites + 1] = readSprite(self, ...)
  while #self.sprites > self.size do self.size = self.size * 2 end
  return #self.sprites - (graphics.isLove11 and 0 or 1)
end
function SpriteBatch:set(id, ...)
  id = num(id, 1) + (graphics.isLove11 and 0 or 1)
  if not self.sprites[id] then error("bad argument #1 (invalid sprite id)", 2) end
  self.sprites[id] = readSprite(self, ...)
end
function SpriteBatch:clear() self.sprites = {} end
function SpriteBatch:getCount() return #self.sprites end
function SpriteBatch:getBufferSize() return self.size end
function SpriteBatch:setBufferSize(n)
  n = num(n, 1)
  if n < 1 then error("bad argument #1 (buffer size must be at least 1)", 2) end
  for i = #self.sprites, n + 1, -1 do self.sprites[i] = nil end
  self.size = n
end
function SpriteBatch:setTexture(img) self.image = check(img, Image, 1) end
function SpriteBatch:getTexture() return self.image end
SpriteBatch.setImage, SpriteBatch.getImage = SpriteBatch.setTexture, SpriteBatch.getTexture
function SpriteBatch:setDrawRange(start, count)
  if start == nil then self.first, self.count = nil, nil return end
  start, count = num(start, 1), num(count, 2)
  if start < 1 or count < 1 then error("invalid draw range", 2) end
  self.first, self.count = start, count
end
function SpriteBatch:getDrawRange()
  if self.first then return self.first, self.count end
  return 1, #self.sprites
end
function SpriteBatch:flush() end
function SpriteBatch:setColor() end

local function drawBatch(self, x, y, r, sx, sy, ox, oy)
  if r ~= nil and r ~= 0 or sx ~= nil and sx ~= 1 or sy ~= nil and sy ~= 1 then
    error("sprite batches can only be drawn translated, not rotated or scaled", 3)
  end
  local img = check(self.image, Image, 1)
  local bx, by = num(x, 2, 0) + tx - num(ox, 7, 0), num(y, 3, 0) + ty - num(oy, 8, 0)
  local first, count = self:getDrawRange()
  for i = first, math.min(first + count - 1, #self.sprites) do
    local s = self.sprites[i]
    if s[7] == 0 and s[9] == 1 and (s[8] == 1 or s[8] == -1) then
      local flip = s[8] < 0
      blit.draw(canvas, img, floor(flip and bx + s[5] + s[10] - s[3] or bx + s[5] - s[10]),
                floor(by + s[6] - s[11]), s[1], s[2], s[3], s[4], flip)
    else
      blit.drawTransformed(canvas, img, s[1], s[2], s[3], s[4], bx + s[5], by + s[6],
                           s[7], s[8], s[9], s[10], s[11])
    end
  end
end


function g.draw(drawable, quad, ...)
  if object.is(drawable, SpriteBatch) then return drawBatch(drawable, quad, ...) end
  if object.is(drawable, Text) then
    render(drawable)
    local img = drawable.image
    if not img then return end
    return drawImage(img, 0, 0, img.width, img.height, drawable.ox, drawable.oy,
                     drawable.font.colored and "normal" or "color", quad, ...)
  end
  check(drawable, Image, 1)
  if quad ~= nil and type(quad) ~= "number" then
    check(quad, Quad, 2)
    return drawImage(drawable, quad.x, quad.y, quad.width, quad.height, 0, 0, nil, ...)
  end
  drawImage(drawable, 0, 0, drawable.width, drawable.height, 0, 0, nil, quad, ...)
end


------------------------------------------------------------------- The window

local cursor
local frameData = realNewImageData(WIDTH, HEIGHT)
local frame = real.newImage(frameData)
frame:setFilter("nearest", "nearest")
local enlarged                        -- For scaling to fractional sizes


function g._setCursor(img, hotx, hoty)
  cursor = img and { image = check(img, Image, 1), x = hotx or 0, y = hoty or 0 }
end


function graphics.getView()
  -- Position of the screen in the window and size of its pixels
  local w, h = real.getDimensions()
  local scale = math.min(w / WIDTH, h / (HEIGHT * graphics.aspect))
  if graphics.aspect == 1 and scale > 1 then scale = floor(scale) end
  local sx, sy = scale, scale * graphics.aspect
  return floor((w - WIDTH * sx) / 2), floor((h - HEIGHT * sy) / 2), sx, sy
end


function g.present()
  local out = ffi.cast("uint32_t*", frameData:getFFIPointer())
  local data, rgba = screen.data, palette.rgba
  for i = 0, WIDTH * HEIGHT - 1 do out[i] = rgba[data[i]] end
  if cursor then
    local img = cursor.image
    local mx, my = graphics.getMouse()
    mx, my = mx - cursor.x, my - cursor.y
    for y = math.max(0, -my), math.min(img.height, HEIGHT - my) - 1 do
      for x = math.max(0, -mx), math.min(img.width, WIDTH - mx) - 1 do
        local i = x + y * img.width
        if img.mask[i] == 0 then out[mx + x + (my + y) * WIDTH] = rgba[img.data[i]] end
      end
    end
  end
  frame:replacePixels(frameData)

  local x, y, sx, sy = graphics.getView()
  real.origin()
  real.clear(0, 0, 0)
  if sx % 1 == 0 and sy % 1 == 0 then
    real.draw(frame, x, y, 0, sx, sy)
  else
    -- Pixels of different sizes would look uneven: enlarge the picture to a
    -- multiple of its size first and reduce it smoothly
    local k = math.ceil(math.max(sx, sy))
    if not enlarged or enlarged:getWidth() ~= WIDTH * k then
      enlarged = real.newCanvas(WIDTH * k, HEIGHT * k, { dpiscale = 1 })
      enlarged:setFilter("linear", "linear")
    end
    real.setCanvas(enlarged)
    real.draw(frame, 0, 0, 0, k, k)
    real.setCanvas()
    real.draw(enlarged, x, y, 0, sx / k, sy / k)
  end
  real.present()
end


function graphics.init(ttf)
  graphics.defaultTTF = ttf
  defaultFont = g.newFont()
  g.reset()
end


return graphics
