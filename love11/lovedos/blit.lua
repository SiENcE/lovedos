--
-- Drawing images into images, a port of src/image.c. An image has two arrays:
-- `data` with palette indices and `mask`, which is 255 for transparent pixels
--

local bit = require("bit")
local ffi = require("ffi")
local band, bor, bnot, arshift, tobit = bit.band, bit.bor, bit.bnot, bit.arshift, bit.tobit
local floor, ceil, sin, cos = math.floor, math.ceil, math.sin, math.cos

local blit = {
  mode = "normal",
  color = 0,
  -- The scissor; x1 and y1 are exclusive
  x0 = -math.huge, y0 = -math.huge, x1 = math.huge, y1 = math.huge,
}


function blit.getClip(dst)
  return math.max(blit.x0, 0), math.max(blit.y0, 0),
         math.min(blit.x1, dst.width), math.min(blit.y1, dst.height)
end


function blit.draw(dst, img, dx, dy, sx, sy, sw, sh, flip, mode)
  -- Draws the rectangle sx, sy, sw, sh of `img` at dx, dy
  local cx0, cy0, cx1, cy1 = blit.getClip(dst)
  local w, color = img.width, blit.color
  local d
  mode = mode or blit.mode

  -- Clip to the source. When flipped its left edge is drawn on the right, so
  -- only clipping its right edge moves the destination
  if sx < 0 then
    sw = sw + sx
    if not flip then dx = dx - sx end
    sx = 0
  end
  if sy < 0 then sh, dy, sy = sh + sy, dy - sy, 0 end
  d = sx + sw - w
  if d > 0 then
    sw = sw - d
    if flip then dx = dx + d end
  end
  if sy + sh > img.height then sh = img.height - sy end

  -- Clip to the destination
  d = cx0 - dx
  if d > 0 then
    sw, dx = sw - d, dx + d
    if not flip then sx = sx + d end
  end
  d = dx + sw - cx1
  if d > 0 then
    sw = sw - d
    if flip then sx = sx + d end
  end
  if dy + sh > cy1 then sh = cy1 - dy end
  d = cy0 - dy
  if d > 0 then sh, sy, dy = sh - d, sy + d, dy + d end
  if sw <= 0 or sh <= 0 then return end

  local out, data, mask = dst.data, img.data, img.mask
  local step = flip and -1 or 1
  for y = 0, sh - 1 do
    local di = dx + (dy + y) * dst.width
    local si = sx + (sy + y) * w + (flip and sw - 1 or 0)
    if mode == "normal" or mode == "fast" and flip then
      for x = 0, sw - 1 do
        out[di + x] = bor(band(out[di + x], mask[si]), data[si])
        si = si + step
      end
    elseif mode == "color" then
      for x = 0, sw - 1 do
        local m = mask[si]
        out[di + x] = bor(band(out[di + x], m), band(bnot(m), color))
        si = si + step
      end
    elseif mode == "fast" then
      ffi.copy(out + di, data + si, sw)
    elseif mode == "and" then
      for x = 0, sw - 1 do
        out[di + x] = band(out[di + x], data[si])
        si = si + step
      end
    else
      for x = 0, sw - 1 do
        out[di + x] = bor(out[di + x], data[si])
        si = si + step
      end
    end
  end
end


local function plot(mode, out, i, s, m, color)
  if mode == "normal" then out[i] = bor(band(out[i], m), s)
  elseif mode == "color" then out[i] = bor(band(out[i], m), band(bnot(m), color))
  elseif mode == "fast" then out[i] = s
  elseif mode == "and" then out[i] = band(out[i], s)
  else out[i] = bor(out[i], s) end
end


function blit.drawTransformed(dst, img, sx, sy, sw, sh, x, y, r, scalex, scaley,
                              ox, oy, mode)
  -- Draws the rectangle rotated by `r` and scaled around ox, oy, which is put
  -- at x, y. The centre of each pixel is mapped back into the source image, in
  -- 16.16 fixed point
  if sx < 0 then sw, ox, sx = sw + sx, ox + sx, 0 end
  if sy < 0 then sh, oy, sy = sh + sy, oy + sy, 0 end
  if sx + sw > img.width then sw = img.width - sx end
  if sy + sh > img.height then sh = img.height - sy end
  if sw <= 0 or sh <= 0 or scalex == 0 or scaley == 0 then return end
  mode = mode or blit.mode

  local c, s = cos(r), sin(r)
  local minx, miny, maxx, maxy = 1e30, 1e30, -1e30, -1e30
  for i = 0, 3 do
    local u = (i % 2 == 1 and sw or 0) - ox
    local v = (i >= 2 and sh or 0) - oy
    local tx = x + c * u * scalex - s * v * scaley
    local ty = y + s * u * scalex + c * v * scaley
    minx, maxx = math.min(minx, tx), math.max(maxx, tx)
    miny, maxy = math.min(miny, ty), math.max(maxy, ty)
  end
  local cx0, cy0, cx1, cy1 = blit.getClip(dst)
  local px0, py0 = math.max(floor(minx), cx0), math.max(floor(miny), cy0)
  local px1, py1 = math.min(ceil(maxx), cx1), math.min(ceil(maxy), cy1)
  if px0 >= px1 or py0 >= py1 then return end

  local ia, ib, ic, id = c / scalex, s / scalex, -s / scaley, c / scaley
  local du, dv = floor(ia * 65536), floor(ic * 65536)
  local out, data, mask, w, color = dst.data, img.data, img.mask, img.width, blit.color
  for py = py0, py1 - 1 do
    local rx, ry = px0 + 0.5 - x, py + 0.5 - y
    local u, v
    if r == 0 then
      -- Rows and columns are independent
      u, v = floor((ia * rx + ox) * 65536), floor((id * ry + oy) * 65536)
    else
      u = floor((ia * rx + ib * ry + ox) * 65536)
      v = floor((ic * rx + id * ry + oy) * 65536)
    end
    local di = py * dst.width
    for px = px0, px1 - 1 do
      local iu, iv = arshift(u, 16), arshift(v, 16)
      if iu >= 0 and iu < sw and iv >= 0 and iv < sh then
        local si = sx + iu + (sy + iv) * w
        plot(mode, out, di + px, data[si], mask[si], color)
      end
      u, v = tobit(u + du), tobit(v + (r == 0 and 0 or dv))
    end
  end
end


return blit
