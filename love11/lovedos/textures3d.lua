--
-- Colors, textures and meshes of the 3D renderer, a port of the first part of
-- src/render3d.c
--

local ffi = require("ffi")
local bit = require("bit")
local palette = require("lovedos.palette")
local band, rshift = bit.band, bit.rshift
local floor, min = math.floor, math.min

local LEVELS, NORMAL, MIPS = 32, 24, 4
local MAX_TEXTURES, MAX_MESHES = 1024, 256

ffi.cdef [[
typedef struct {
  uint8_t *mip[4];                  /* Rows are 256 pixels apart */
  int mask[4];
  int width, height, offsetu, offsetv, frame, glow;
} lovedos_texture;
]]

local textures3d = {}


------------------------------------------------------------------------ Tables

local colormap = ffi.new("uint8_t[?]", LEVELS * 256)    -- [light level][color]
local blendmap = ffi.new("uint8_t[65536]")              -- [color behind][color]
local colormapCount = 0
local shade = { 0, 0, 0 }
local glowColor = ffi.new("uint8_t[256]")
local blendReady = ffi.new("uint8_t[256]")
local nearestCache, nearestCount = ffi.new("uint8_t[32768]"), 0

local textures = ffi.new("lovedos_texture[?]", MAX_TEXTURES)
local textureCount = 1                -- Texture 0 is "none"
local meshes = {}


local lastNearest = 1

local function nearestColor(r, g, b)
  -- The palette's color closest to the given one
  local rgb, count = palette.rgb, palette.count
  local best = lastNearest < count and lastNearest or 1
  local dg, dr, db = rgb[best * 3 + 1] - g, rgb[best * 3] - r, rgb[best * 3 + 2] - b
  local bestDist = dg * dg * 4 + dr * dr * 3 + db * db * 2
  for i = 1, count - 1 do
    dg, dr, db = rgb[i * 3 + 1] - g, rgb[i * 3] - r, rgb[i * 3 + 2] - b
    local dist = dg * dg * 4 + dr * dr * 3 + db * db * 2
    if dist < bestDist then bestDist, best = dist, i end
  end
  lastNearest = best
  return best
end


local function nearestCached(r, g, b)
  -- Less precise (5 bits per channel) but remembers the results
  local key = floor(r / 8) * 1024 + floor(g / 8) * 32 + floor(b / 8)
  if nearestCount ~= palette.count then
    ffi.fill(nearestCache, 32768)
    nearestCount = palette.count
  end
  if nearestCache[key] == 0 then nearestCache[key] = nearestColor(r, g, b) end
  return nearestCache[key]
end


function textures3d.updateColormap()
  -- Adds colors allocated since the last call
  if colormapCount == palette.count then return end
  if colormapCount == 0 then
    -- Transparent pixels in opaque textures
    local black = nearestColor(shade[1], shade[2], shade[3])
    for l = 0, LEVELS - 1 do colormap[l * 256] = black end
    colormapCount = 1
  end
  for i = colormapCount, palette.count - 1 do
    local r, g, b = palette.idxToColor(i)
    local function light(c, k, l)
      c = floor(c * l / NORMAL)
      if l < NORMAL then c = c + floor(shade[k] * (NORMAL - l) / NORMAL) end
      return min(c, 255)
    end
    for l = 0, LEVELS - 1 do
      if glowColor[i] ~= 0 or l == NORMAL then
        colormap[l * 256 + i] = i
      else
        colormap[l * 256 + i] = nearestColor(light(r, 1, l), light(g, 2, l), light(b, 3, l))
      end
    end
  end
  colormapCount = palette.count
end


function textures3d.setShade(r, g, b)
  -- The color surfaces without light fade to
  shade = { r, g, b }
  colormapCount = 0
  ffi.fill(blendReady, 256)
end


function textures3d.setGlow(color)
  glowColor[color] = 1
  if color < colormapCount then
    for l = 0, LEVELS - 1 do colormap[l * 256 + color] = color end
  end
  for i = 1, textureCount - 1 do
    local t = textures[i]
    for y = 0, t.height - 1 do
      for x = 0, t.width - 1 do
        if t.mip[0][y * 256 + x] == color then t.glow = 1 end
      end
    end
  end
end


---------------------------------------------------------- Textures and meshes

local shelves, pages = {}, {}         -- `pages` keeps them from being collected

local function allocTexels(width, height)
  -- Textures are stored in pages with rows of 256 pixels, so that the offset
  -- of a texel is simply v * 256 + u. Smaller ones are put side by side
  local shelf = shelves[height]
  if not shelf or shelf.used + width > 256 then
    shelf = { page = ffi.new("uint8_t[?]", 256 * height), used = 0 }
    shelves[height] = shelf
    pages[#pages + 1] = shelf.page
  end
  shelf.used = shelf.used + width
  return shelf.page + shelf.used - width
end


local function reduce(src, i)
  -- Average of four texels of the next larger size
  local px = { src[i], src[i + 1], src[i + 256], src[i + 257] }
  local r, g, b, n, glow = 0, 0, 0, 0, 0
  for k = 1, 4 do
    if px[k] ~= 0 then
      local cr, cg, cb = palette.idxToColor(px[k])
      r, g, b, n = r + cr, g + cg, b + cb, n + 1
      if glowColor[px[k]] ~= 0 then glow = px[k] end
    end
  end
  if n < 2 then return 0 end
  if px[1] == px[2] and px[1] == px[3] and px[1] == px[4] then return px[1] end
  if glow ~= 0 then return glow end
  return nearestCached(floor(r / n), floor(g / n), floor(b / n))
end


function textures3d.newTexture(img, id)
  -- Returns the id or nil and an error message. With an id, the picture of
  -- this texture is replaced
  local t = textures[id or textureCount]
  if id then
    if img.width ~= t.width or img.height ~= t.height then
      return nil, "the image must have the size of the texture it replaces"
    end
  elseif textureCount >= MAX_TEXTURES then return nil, "too many textures" end
  if img.width > 256 or img.height > 256 then
    return nil, "textures can't be larger than 256x256"
  end
  if id then t.glow = 0
  else t.width, t.height, t.frame = img.width, img.height, textureCount end
  local w, h = 8, 8
  while w < img.width do w = w * 2 end
  while h < img.height do h = h * 2 end
  for m = 0, MIPS - 1 do
    local mw, mh = rshift(w, m), rshift(h, m)
    local out = id and t.mip[m] or allocTexels(mw, mh)
    t.mip[m], t.mask[m] = out, (mh - 1) * 256 + mw - 1
    for y = 0, mh - 1 do
      for x = 0, mw - 1 do
        local c = 0
        if m > 0 then
          c = reduce(t.mip[m - 1], y * 512 + x * 2)
        elseif x < img.width and y < img.height then
          c = img.data[x + y * img.width]
          if glowColor[c] ~= 0 then t.glow = 1 end
        end
        out[x + y * 256] = c
      end
    end
  end
  if id then return id end
  textureCount = textureCount + 1
  return textureCount - 1
end


function textures3d.getTexture(id)
  return id > 0 and id < textureCount and textures[id] or nil
end
local getTexture = textures3d.getTexture


local function prepareColor(c)
  -- What the translucent color looks like in front of all others
  blendReady[c] = 1
  local r, g, b = palette.idxToColor(c)
  for d = 1, palette.count - 1 do
    local dr, dg, db = palette.idxToColor(d)
    blendmap[d * 256 + c] = nearestCached(floor((r + dr) / 2), floor((g + dg) / 2),
                                          floor((b + db) / 2))
  end
  blendmap[c] = c
end


function textures3d.prepareBlend(id)
  -- Fills the parts of the blend table needed for the texture: its colors in
  -- all light levels
  local t = getTexture(id)
  if not t then return false end
  textures3d.updateColormap()
  for m = 0, MIPS - 1 do
    for y = 0, rshift(t.mask[m], 8) do
      for x = 0, band(t.mask[m], 0xff) do
        local texel = t.mip[m][x + y * 256]
        for l = 0, LEVELS - 1 do
          local c = colormap[l * 256 + texel]
          if blendReady[c] == 0 then prepareColor(c) end
        end
      end
    end
  end
  return true
end


function textures3d.newMesh(mesh)
  if #meshes >= MAX_MESHES - 1 then return nil end
  meshes[#meshes + 1] = mesh
  return #meshes
end

function textures3d.getMesh(id) return meshes[id] end


textures3d.colormap, textures3d.blendmap, textures3d.textures = colormap, blendmap, textures

return textures3d
