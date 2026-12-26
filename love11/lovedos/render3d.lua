--
-- The 3D renderer, a port of src/render3d.c, where the ideas are explained;
-- keep both the same. Numbers are kept in C structures, which gives them the
-- same precision as there.
--

local ffi = require("ffi")
local bit = require("bit")
local world3d = require("lovedos.world3d")
local textures3d = require("lovedos.textures3d")
local band, bor, bxor = bit.band, bit.bor, bit.bxor
local lshift, rshift, arshift, tobit = bit.lshift, bit.rshift, bit.arshift, bit.tobit
local floor, ceil, abs, min, max, sqrt = math.floor, math.ceil, math.abs, math.min, math.max, math.sqrt
local cell, edgeOpen, getDoor = world3d.cell, world3d.edgeOpen, world3d.getDoor
local SOLID, DIAGONAL = world3d.SOLID, world3d.DIAGONAL
local FREE, SPRITE, MODEL = world3d.FREE, world3d.SPRITE, world3d.MODEL

local NORMAL, TEXELS, MIPS = 24, 64, 4
local LIGHT_MAX = world3d.LIGHT_MAX
local NEAR = 0.03
local MAX_ROWS, MAX_COLS, MAX_SPANS = 200, 320, 6000
local MAX_ITEMS, MAX_NODES = 512, 1024
local ARENA_SIZE = 32768

ffi.cdef [[
typedef struct { float o, x, y; } lovedos_grad;   /* o + x * dx + y * dy */
typedef struct {
  lovedos_grad i, u, v;             /* 1/z, u/z and v/z */
  float key, mipScale;
  int stamp;
} lovedos_plane;
typedef struct { float x, y, z; } lovedos_vert;

typedef struct {
  int width, height, pitch, stamp, basex, basey;
  float x, y, z;
  float fwd[3], right[3], up[3];
  float sina, cosa, sinp, cosp;
  float fx, fy, ifx, ify, cx, cy, fx16, fy16, cx16, cy16;
  float torch, fog;
  float mipz[4];
} lovedos_view;

typedef struct {                    /* The polygon being drawn */
  int mode, flatRows, offsetu, offsetv;
  int light, lightu, lightv, lightuv, u0, v0;
  int evenLight, canSkip;
  int y, dst;
  float ri, ru, rv;
  int mip, shift, mask, ready, depth, u, v, du, dv, step;
} lovedos_poly;

typedef struct {                    /* The cell being drawn */
  int x, y;
  int window[4];
  float gx[4], gd[4];
  int lightFloor[4], lightCeil[4];
} lovedos_current;

typedef struct {
  int kind, cellx, celly, edge, id, saved;
  int box[4];
} lovedos_item;

typedef union { float f; uint32_t i; } lovedos_bits;
]]

-- The functions for textures and meshes belong to this module, too
local render3d = setmetatable({}, { __index = textures3d })
local colormap, blendmap, textures = textures3d.colormap, textures3d.blendmap, textures3d.textures
local getTexture, getMesh = textures3d.getTexture, textures3d.getMesh
world3d.getMesh = getMesh

-- Affine mapping is used if it is off by less than 3/4 of a texel
local maxError = ffi.new("const float[4]", { 0.75 * 4, 1.5 * 4, 3 * 4, 6 * 4 })
local OPAQUE, MASKED, BLEND = 0, 1, 2


local function trunc(x) return x < 0 and ceil(x) or floor(x) end

-- Rounds to the nearest integer, like the FPU does
local toInt = tobit

local function mulHigh(a, b) return floor(a * b / 4294967296) end

local filterEnabled, detailMode = true, 1

function render3d.setFilter(enable) filterEnabled = enable end
function render3d.setDetail(detail) detailMode = detail end


------------------------------------------------------------------- Inner loops

local function fill(mode, buf, dst, tex, mask, p, l, n, p0, p1, l0, l1)
  -- Draws n pixels. `p` has the texture coordinates, each 8.8 fixed point:
  -- v << 16 | u, and `l` the light. The two steps for each, added alternately,
  -- differ by the dither pattern; the last pixel uses p1 and l1
  if band(n, 1) == 1 then p0, p1, l0, l1 = p1, p0, l1, l0 end
  if mode == OPAQUE then
    for i = dst, dst + n - 1 do
      local texel = tex[band(bor(band(rshift(p, 16), 0xff00), band(rshift(p, 8), 0xff)), mask)]
      buf[i] = colormap[bor(band(l, 0x1f00), texel)]
      p, l = tobit(p + p0), tobit(l + l0)
      p0, p1, l0, l1 = p1, p0, l1, l0
    end
  elseif mode == MASKED then
    for i = dst, dst + n - 1 do
      local texel = tex[band(bor(band(rshift(p, 16), 0xff00), band(rshift(p, 8), 0xff)), mask)]
      if texel ~= 0 then buf[i] = colormap[bor(band(l, 0x1f00), texel)] end
      p, l = tobit(p + p0), tobit(l + l0)
      p0, p1, l0, l1 = p1, p0, l1, l0
    end
  else
    for i = dst, dst + n - 1 do
      local texel = tex[band(bor(band(rshift(p, 16), 0xff00), band(rshift(p, 8), 0xff)), mask)]
      buf[i] = blendmap[buf[i] * 256 + colormap[bor(band(l, 0x1f00), texel)]]
      p, l = tobit(p + p0), tobit(l + l0)
      p0, p1, l0, l1 = p1, p0, l1, l0
    end
  end
end


------------------------------------------------------------------------- Maths

local reciprocal = ffi.new("int[?]", MAX_COLS + 1)      -- 2^32 / n
reciprocal[1], reciprocal[2] = 0x7fffffff, 0x7fffffff
for i = 3, MAX_COLS do reciprocal[i] = floor(4294967296 / i) end

local view = ffi.new("lovedos_view")
local world                           -- Being drawn
local viewBuf, viewStart              -- Array and position of the top left pixel


local function setGradient(g, x, y, z)
  -- (x, y, z) dot the view ray through a pixel, as function of the pixel
  local fwd, right, up = view.fwd, view.right, view.up
  g.x = (x * right[0] + y * right[1]) * view.ifx
  g.y = -(x * up[0] + y * up[1] + z * up[2]) * view.ify
  g.o = x * fwd[0] + y * fwd[1] + z * fwd[2] - g.x * view.cx - g.y * view.cy
end


local function setPlane(p, ox, oy, oz, sx, sy, sz, tx, ty, tz)
  -- Mapping of a plane through `o` (relative to the camera, where u = v = 0)
  -- with the directions `s` and `t` for one texel along u and v
  local nx, ny, nz = sy * tz - sz * ty, sz * tx - sx * tz, sx * ty - sy * tx
  local d = ox * nx + oy * ny + oz * nz
  if abs(d) < 1e-9 then d = 1e-9 end
  d = 1 / d
  setGradient(p.i, nx * d, ny * d, nz * d)
  setGradient(p.u, (ty * oz - tz * oy) * d, (tz * ox - tx * oz) * d, (tx * oy - ty * ox) * d)
  setGradient(p.v, (oy * sz - oz * sy) * d, (oz * sx - ox * sz) * d, (ox * sy - oy * sx) * d)
  p.mipScale = 0
end


------------------------------------------------------- Open spans of each row

local spanX0, spanX1 = ffi.new("int[?]", MAX_SPANS), ffi.new("int[?]", MAX_SPANS)
local spanNext = ffi.new("int[?]", MAX_SPANS)
local rowSpans = ffi.new("int[?]", MAX_ROWS)      -- First span of each row or -1
local freeSpan, spanCount, openRows = -1, 0, 0


local function initSpans()
  for y = 0, view.height - 1 do
    spanX0[y], spanX1[y], spanNext[y], rowSpans[y] = 0, view.width, -1, y
  end
  spanCount, freeSpan, openRows = view.height, -1, view.height
end


local function windowOpen(x0, y0, x1, y1)
  -- Is anything within the rectangle still open?
  for y = y0, y1 - 1 do
    local s = rowSpans[y]
    while s >= 0 and spanX0[s] < x1 do
      if spanX1[s] > x0 then return true end
      s = spanNext[s]
    end
  end
  return false
end


-- Saved spans: for each row of the box the number of spans followed by their
-- start and end
local arena = ffi.new("int16_t[?]", ARENA_SIZE)
local arenaUsed = 0


local function saveSpans(box)
  -- Returns the position in the arena or -1 if nothing is visible
  local p, x0, x1, any = arenaUsed, box[0], box[2], false
  for y = box[1], box[3] - 1 do
    local count, n = p, 0
    p = p + 1
    if p > ARENA_SIZE - MAX_COLS then return -1 end
    local s = rowSpans[y]
    while s >= 0 and spanX0[s] < x1 do
      if spanX1[s] > x0 then
        arena[p], arena[p + 1] = max(spanX0[s], x0), min(spanX1[s], x1)
        p, n, any = p + 2, n + 1, true
      end
      s = spanNext[s]
    end
    arena[count] = n
  end
  if not any then return -1 end
  local start = arenaUsed
  arenaUsed = p
  return start
end


---------------------------------------------------------------- Drawing spans

local poly = ffi.new("lovedos_poly")
local polyPlane, polyTex, polyTexels


local function clampLight(l)
  return l < 0 and 0 or l > LIGHT_MAX and LIGHT_MAX or l
end


local function cellLight(u, v)
  -- Bilinear interpolation between the corners of the cell, relative to
  -- poly.light
  local fu, fv = arshift(u - poly.u0, 10), arshift(v - poly.v0, 10)
  return arshift(poly.lightu * fu + (poly.lightv + arshift(poly.lightuv * fu, 12)) * fv, 12)
end


local function setEven()
  -- Differences of less than a quarter of a level can't be seen
  poly.evenLight = abs(poly.lightu) + abs(poly.lightv) + abs(poly.lightuv) < 64 and 1 or 0
end


local function depthLight(iz, z)
  -- The light carried by the player and the fog
  return toInt(view.torch * min(iz, 2) - view.fog * z)
end


local function selectMip(z)
  if z < view.mipz[0] then return 0 end
  if z < view.mipz[1] then return 1 end
  return z < view.mipz[2] and 2 or 3
end


-- 2x2 dither patterns at [y & 1][x & 1] for the light and (in 1/256 texels) for
-- the texture coordinates, which approximates bilinear filtering: the offset to
-- a pixel's values, and the difference to the pixels next to it
local ditherLight = ffi.new("const int[4]", { 0, 128, 192, 64 })
local ditherU = ffi.new("const int[4]", { -64, 0, 64, -128 })
local ditherV = ffi.new("const int[4]", { -128, 64, 0, -64 })
local ditherP, ditherDP = ffi.new("int[4]"), ffi.new("int[4]")
local ditherL, ditherDL = ffi.new("int[4]"), ffi.new("int[4]")


local function initDither()
  for i = 0, 3 do
    local k = bxor(i, 1)
    ditherL[i], ditherDL[i] = ditherLight[i], ditherLight[k] - ditherLight[i]
    ditherP[i], ditherDP[i] = 0, 0
    if filterEnabled then
      ditherP[i] = ditherV[i] * 65536 + ditherU[i]
      ditherDP[i] = (ditherV[k] - ditherV[i]) * 65536 + ditherU[k] - ditherU[i]
    end
  end
end


local function pack(u, v) return tobit(lshift(v, 16) + band(u, 0xffff)) end


local function ditherAt(x) return band(poly.y, 1) * 2 + band(x, 1) end


local function fillSpan(x, n, p, l, step, dl)
  -- `p` and `l` without dithering, which is added here
  local d, e = ditherAt(x), ditherAt(x + n)
  fill(poly.mode, viewBuf, poly.dst + x, polyTexels, poly.mask,
       tobit(p + ditherP[d]), l + ditherL[d], n,
       tobit(step + ditherDP[e]), tobit(step - ditherDP[e]),
       dl + ditherDL[e], dl - ditherDL[e])
end


local function drawRun(x, n, u, v, l0, l1)
  -- A span with linear texture coordinates and light, using poly.du, poly.dv
  -- and poly.step
  local shift, dl = poly.shift, 0
  if l0 ~= l1 then
    dl = mulHigh((l1 - l0) * 256, reciprocal[n])
  elseif l0 == 0 and poly.canSkip ~= 0 then
    ffi.fill(viewBuf + poly.dst + x, n, colormap[0])
    return
  end
  u, v = tobit(u + poly.offsetu), tobit(v + poly.offsetv)
  -- Start again every 32 pixels as the steps only have 8 bits after the point
  local k, light = band(n - 1, 31) + 1, l0 * 256
  while n > 0 do
    fillSpan(x, k, pack(arshift(u, shift), arshift(v, shift)), arshift(light, 8),
             poly.step, arshift(dl, 8))
    x, n = x + k, n - k
    u, v = tobit(u + poly.du * k), tobit(v + poly.dv * k)
    light = light + dl * k
    k = 32
  end
end


local function setMipLevel(mip)
  poly.shift = 8 + mip
  poly.mask = polyTex.mask[mip]
  polyTexels = polyTex.mip[mip]
end


local function packStep()
  poly.step = tobit(lshift(arshift(poly.dv, poly.shift), 16) + arshift(poly.du, poly.shift))
end


local function drawFlatSpan(x, n)
  -- The depth is the same in the whole row: linear mapping is exact
  if poly.ready == 0 then
    -- First span of the polygon in this row
    local p = polyPlane
    local iz = max(poly.ri, 1e-3)
    local z = 1 / iz
    local m = z * 65536
    poly.ready = 1
    poly.du, poly.dv = toInt(p.u.x * m), toInt(p.v.x * m)
    poly.u, poly.v = toInt(poly.ru * m), toInt(poly.rv * m)
    poly.depth = poly.light + depthLight(iz, z)
    -- Floors get narrower in the distance much faster than they get smaller:
    -- use the average of both
    setMipLevel(selectMip(p.mipScale ~= 0 and z * (0.5 + z * p.mipScale) or z))
    packStep()
  end
  local u, v = tobit(poly.u + x * poly.du), tobit(poly.v + x * poly.dv)
  local l0, l1
  if poly.evenLight ~= 0 then
    l0 = clampLight(poly.depth)
    l1 = l0
  else
    l0 = clampLight(poly.depth + cellLight(u, v))
    l1 = clampLight(poly.depth + cellLight(tobit(u + poly.du * n), tobit(v + poly.dv * n)))
  end
  drawRun(x, n, u, v, l0, l1)
end


local function drawBentSpan(x, n, step)
  -- Perspective correction every 1 << step pixels. Texture coordinates are 8.8
  -- fixed point and in texels of the reduced texture here
  local p, shift = polyPlane, poly.shift
  local iz = poly.ri + x * p.i.x
  local uz = poly.ru + x * p.u.x
  local vz = poly.rv + x * p.v.x
  local size, scale = lshift(1, step), 65536 / lshift(1, shift)
  local base = pack(arshift(poly.offsetu, shift), arshift(poly.offsetv, shift))

  iz = max(iz, 1e-3)
  local m = 1 / iz
  local l = poly.light + depthLight(iz, m)
  m = m * scale
  local u, v = toInt(uz * m), toInt(vz * m)

  -- The span is a straight line on the texture, so the light between its ends
  -- depends linearly on u; the light depending on the depth is close to linear
  -- on the screen
  local ie = max(iz + n * p.i.x, 1e-3)
  local ze, lu = 1 / ie, 0
  local lx = poly.light + depthLight(ie, ze) - l
  if poly.evenLight == 0 then
    ze = ze * scale
    local u1, v1 = toInt((uz + n * p.u.x) * ze), toInt((vz + n * p.v.x) * ze)
    local start = cellLight(lshift(u, shift), lshift(v, shift))
    local dl = cellLight(lshift(u1, shift), lshift(v1, shift)) - start
    l, u1 = l + start, u1 - u
    if abs(u1) > 64 then lu = trunc(dl * 4096 / u1) else lx = lx + dl end
  end
  local l0 = clampLight(l)
  lx = arshift(lshift(mulHigh(lx * 256, reciprocal[n]), step), 8)

  while n > 0 do
    local k = min(n, size)
    iz, uz, vz = iz + p.i.x * k, uz + p.u.x * k, vz + p.v.x * k
    if k < size then iz = max(iz, 1e-3) end
    m = scale / iz
    local un, vn = toInt(uz * m), toInt(vz * m)
    local du, dv = tobit(un - u), tobit(vn - v)
    l = l + arshift(du * lu, 12) + lx
    local l1, s, dl = clampLight(l), nil, nil
    if k < size then
      local r = reciprocal[k]
      s, dl = tobit(lshift(mulHigh(dv, r), 16) + mulHigh(du, r)), mulHigh(l1 - l0, r)
    else
      s = tobit(lshift(arshift(dv, step), 16) + arshift(du, step))
      dl = arshift(l1 - l0, step)
    end
    fillSpan(x, k, tobit(base + pack(u, v)), l0, s, dl)
    x, n, u, v, l0 = x + k, n - k, un, vn, l1
  end
end


local function drawWallSpan(x, n)
  -- The exact position in the middle of the span and the change there, which
  -- takes a single division
  local p = polyPlane
  local h = (n - 1) * 0.5
  local xm = x + h
  local iz = max(poly.ri + xm * p.i.x, 1e-3)
  local z = 1 / iz
  local um, vm = (poly.ru + xm * p.u.x) * z, (poly.rv + xm * p.v.x) * z
  local du, dv = (p.u.x - um * p.i.x) * z, (p.v.x - vm * p.i.x) * z
  if poly.mip < 0 then setMipLevel(selectMip(z)) end
  if n >= 4 then
    -- Is the texture bent too much?
    local w, limit = abs(p.i.x) * n, maxError[poly.shift - 8]
    local bend = (abs(du) + abs(dv)) * w * n
    if bend + limit * w >= limit * iz then
      -- The error grows with the square of the length: use the longest steps for
      -- which it is small enough
      local step = 4
      if n > 32 then
        bend, limit = bend * 2048, limit * iz * n * n
        if bend < limit then step = bend * 4 < limit and 6 or 5 end
      end
      return drawBentSpan(x, n, step)
    end
  end
  poly.du, poly.dv = toInt(du * 65536), toInt(dv * 65536)
  packStep()
  local u, v = toInt((um - du * h) * 65536), toInt((vm - dv * h) * 65536)
  local d = poly.light + depthLight(iz, z)
  local l0, l1
  if poly.evenLight ~= 0 then
    l0 = clampLight(d)
    l1 = l0
  else
    l0 = clampLight(d + cellLight(u, v))
    l1 = clampLight(d + cellLight(tobit(u + poly.du * n), tobit(v + poly.dv * n)))
  end
  drawRun(x, n, u, v, l0, l1)
end


local statPolys, statSpans, statPixels = 0, 0, 0

local function drawSpan(x0, x1)
  statSpans, statPixels = statSpans + 1, statPixels + x1 - x0
  if poly.flatRows ~= 0 then drawFlatSpan(x0, x1 - x0) else drawWallSpan(x0, x1 - x0) end
end


------------------------------------------------------------- Drawing polygons

local rowLeft, rowRight = ffi.new("int[?]", MAX_ROWS), ffi.new("int[?]", MAX_ROWS)
local screenX, screenY = ffi.new("int[16]"), ffi.new("int[16]")   -- 28.4 fixed point
local minInverse, maxInverse = 0, 0   -- 1 / depth of the corners


local function projectVertex(x, y, z, i)
  local iz = 1 / z
  minInverse, maxInverse = min(minInverse, iz), max(maxInverse, iz)
  screenX[i] = toInt(view.cx16 + view.fx16 * x * iz)
  screenY[i] = toInt(view.cy16 - view.fy16 * y * iz)
end


local function projectPolygon(v, n, near, box)
  -- Clips a polygon to the near plane, projects it to screenX/Y and limits
  -- `box` to its bounds. Returns the number of corners, 0 if invisible
  local count, behind = 0, 0
  for i = 0, n - 1 do if v[i].z < near then behind = behind + 1 end end
  if behind == n then return 0 end
  minInverse, maxInverse = 1e9, 0
  for i = 0, n - 1 do
    local a, b = v[i], v[i + 1 < n and i + 1 or 0]
    if a.z >= near then
      projectVertex(a.x, a.y, a.z, count)
      count = count + 1
    end
    if (a.z < near) ~= (b.z < near) then
      -- The edge is cut. Always calculated from the same side, so that both
      -- polygons sharing an edge get the same point
      if a.z < near then a, b = b, a end
      local t = (a.z - near) / (a.z - b.z)
      projectVertex(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, near, count)
      count = count + 1
    end
  end
  local minx, miny, maxx, maxy = screenX[0], screenY[0], screenX[0], screenY[0]
  for i = 1, count - 1 do
    minx, maxx = min(minx, screenX[i]), max(maxx, screenX[i])
    miny, maxy = min(miny, screenY[i]), max(maxy, screenY[i])
  end
  box[0], box[1] = max(box[0], arshift(minx, 4)), max(box[1], arshift(miny, 4))
  box[2], box[3] = min(box[2], arshift(maxx, 4) + 1), min(box[3], arshift(maxy, 4) + 1)
  return box[0] < box[2] and box[1] < box[3] and count or 0
end


local function scanEdge(a, b, left, box)
  -- Fills rowLeft or rowRight for one edge
  if screenY[a] > screenY[b] then a, b, left = b, a, not left end
  local y0 = max(arshift(screenY[a] + 7, 4), box[1])
  local y1 = min(arshift(screenY[b] + 7, 4), box[3])
  if y0 >= y1 then return end
  local slope = (screenX[b] - screenX[a]) / (screenY[b] - screenY[a])
  local fx = (screenX[a] + (y0 * 16 + 8 - screenY[a]) * slope) * 0.0625
  -- Polygons are drawn slightly too large (1/16 pixel), which closes gaps where
  -- edges of different lengths meet. It is hidden behind the closer ones, as
  -- each pixel is drawn once
  fx = fx + (left and 0.4375 or 0.5625)
  local last = fx + slope * (y1 - y0)
  if abs(slope) > 16000 or abs(fx) > 16000 or abs(last) > 16000 then
    -- Would overflow in fixed point
    for y = y0, y1 - 1 do
      local x = trunc(max(box[0], min(box[2], fx)))
      if left then rowLeft[y] = x else rowRight[y] = x end
      fx = fx + slope
    end
    return
  end
  local x, dx = toInt(fx * 65536), toInt(slope * 65536)
  if left then
    for y = y0, y1 - 1 do
      rowLeft[y] = max(arshift(x, 16), box[0])
      x = x + dx
    end
  else
    for y = y0, y1 - 1 do
      rowRight[y] = min(arshift(x, 16), box[2])
      x = x + dx
    end
  end
end


local function scanEdges(n, box)
  -- Fills rowLeft/rowRight for the convex polygon in screenX/Y and limits `box`
  -- to its rows. Returns false if it has no area
  local area, top, bottom = 0, screenY[0], screenY[0]
  for i = 0, n - 1 do
    local k = i + 1 < n and i + 1 or 0
    area = area + (screenX[k] - screenX[i]) * (screenY[k] + screenY[i])
    top, bottom = min(top, screenY[i]), max(bottom, screenY[i])
  end
  if abs(area) < 6 then return false end
  -- Rows whose centre is within the polygon
  box[1], box[3] = max(box[1], arshift(top + 7, 4)), min(box[3], arshift(bottom + 7, 4))
  for y = box[1], box[3] - 1 do rowLeft[y], rowRight[y] = box[2], box[0] end
  -- Edges going down are on the right of a clockwise polygon
  for i = 0, n - 1 do scanEdge(i, i + 1 < n and i + 1 or 0, area > 0, box) end
  return box[1] < box[3]
end


local function setRow(y)
  local p, fy = polyPlane, y + 0.5
  poly.y = y
  poly.dst = viewStart + y * view.pitch
  poly.ready = 0
  poly.ri = p.i.o + p.i.y * fy + p.i.x * 0.5
  poly.ru = p.u.o + p.u.y * fy + p.u.x * 0.5
  poly.rv = p.v.o + p.v.y * fy + p.v.x * 0.5
end


local function nextRow()
  local p = polyPlane
  poly.y = poly.y + 1
  poly.dst = poly.dst + view.pitch
  poly.ready = 0
  poly.ri, poly.ru, poly.rv = poly.ri + p.i.y, poly.ru + p.u.y, poly.rv + p.v.y
end


local function setMip()
  -- Most polygons need a single size of the texture
  if poly.flatRows ~= 0 then return end
  local a, b = selectMip(1 / minInverse), selectMip(1 / maxInverse)
  poly.mip = a == b and a or -1
  if a == b then setMipLevel(a) end
end


local function setTexture(tex, mode)
  local t = getTexture(tex) or textures[1]
  polyTex = textures[t.frame]
  poly.offsetu, poly.offsetv, poly.mode = t.offsetu, t.offsetv, mode
  poly.canSkip = mode == OPAQUE and polyTex.glow == 0 and 1 or 0
end


local function releaseSpan(s)
  spanNext[s] = freeSpan
  freeSpan = s
end


local function drawOpenRow(y, l, r)
  -- Draws from l to r into the open spans of the row and closes them
  local prev, s = -1, rowSpans[y]
  while s >= 0 and spanX0[s] < r do
    local following, x0, x1 = spanNext[s], spanX0[s], spanX1[s]
    if x1 <= l then
      prev = s
    else
      local a, b = max(x0, l), min(x1, r)
      drawSpan(a, b)
      if a == x0 and b == x1 then
        -- Nothing left of it
        if prev >= 0 then
          spanNext[prev] = following
        else
          rowSpans[y] = following
          if following < 0 then openRows = openRows - 1 end
        end
        releaseSpan(s)
      elseif a == x0 then
        spanX0[s], prev = b, s
      elseif b == x1 then
        spanX1[s], prev = a, s
      else
        -- Split into two
        local k = freeSpan
        if k >= 0 then
          freeSpan = spanNext[k]
        elseif spanCount < MAX_SPANS then
          k, spanCount = spanCount, spanCount + 1
        end
        if k >= 0 then
          spanX0[k], spanX1[k], spanNext[k] = b, x1, following
          spanNext[s], spanX1[s] = k, a
        end
        return
      end
    end
    s = following
  end
end


local polyBox = ffi.new("int[4]")

local function preparePolygon(v, n, window)
  -- Common to drawOpen() and drawSaved(): projects the polygon and finds the
  -- rows and columns it covers
  ffi.copy(polyBox, window, 16)
  local count = projectPolygon(v, n, NEAR, polyBox)
  if count == 0 or not scanEdges(count, polyBox) then return false end
  statPolys = statPolys + 1
  setMip()
  setRow(polyBox[1])
  return true
end


local function drawOpen(v, n, window)
  -- Draws a polygon into the open spans and closes them
  if not preparePolygon(v, n, window) then return end
  for y = polyBox[1], polyBox[3] - 1 do
    if rowLeft[y] < rowRight[y] then drawOpenRow(y, rowLeft[y], rowRight[y]) end
    nextRow()
  end
end


local function drawSaved(v, n, it)
  -- Draws a polygon where the saved spans of the item are
  if not preparePolygon(v, n, it.box) then return end
  local p = it.saved
  for _ = it.box[1], polyBox[1] - 1 do p = p + 1 + arena[p] * 2 end
  for y = polyBox[1], polyBox[3] - 1 do
    local count = arena[p]
    p = p + 1
    for _ = 1, count do
      local a, b = max(arena[p], rowLeft[y]), min(arena[p + 1], rowRight[y])
      if a < b then drawSpan(a, b) end
      p = p + 2
    end
    nextRow()
  end
end


------------------------------------------------------------------------- Cells

-- Texture mappings of walls along grid lines and of floors by height
local wallPlanes = ffi.new("lovedos_plane[130]")
local floorPlanes = ffi.new("lovedos_plane[16]")
local tempPlane = ffi.new("lovedos_plane")
local bits = ffi.new("lovedos_bits")

-- Things drawn after the walls
local ITEM_OBJECT, ITEM_WATER, ITEM_DOOR = 0, 1, 2
local items, itemCount = ffi.new("lovedos_item[?]", MAX_ITEMS), 0

-- Lists of the objects in each cell
local nodeObject, nodeNext = ffi.new("int[?]", MAX_NODES), ffi.new("int[?]", MAX_NODES)

local cornerX = ffi.new("const int[4]", { 0, 1, 1, 0 })
local cornerY = ffi.new("const int[4]", { 0, 0, 1, 1 })
local edgeDx = ffi.new("const int[4]", { 0, 1, 0, -1 })
local edgeDy = ffi.new("const int[4]", { -1, 0, 1, 0 })

local cur = ffi.new("lovedos_current")
local curCell


local function toView(v, x, y, z)
  -- From a position relative to the camera
  local d = x * view.cosa + y * view.sina
  v.x = y * view.cosa - x * view.sina
  v.z = d * view.cosp + z * view.sinp
  v.y = z * view.cosp - d * view.sinp
end


local function setHeight(v, x, d, z)
  z = z - view.z
  v.x = x
  v.z = d * view.cosp + z * view.sinp
  v.y = z * view.cosp - d * view.sinp
end


local function setCorners()
  -- The corners of the current cell in view space: x and horizontal distance
  for k = 0, 3 do
    local dx, dy = cur.x + cornerX[k] - view.x, cur.y + cornerY[k] - view.y
    cur.gx[k] = dy * view.cosa - dx * view.sina
    cur.gd[k] = dx * view.cosa + dy * view.sina
  end
end


local function getFloorPlane(z)
  bits.f = z
  local i = band(bxor(bits.i, rshift(bits.i, 17), rshift(bits.i, 21)), 15)
  local p = floorPlanes[i]
  if p.stamp ~= view.stamp or p.key ~= z then
    local h = z - view.z
    if abs(h) < 1e-4 then h = 1e-4 end
    p.stamp, p.key = view.stamp, z
    setGradient(p.i, 0, 0, 1 / h)
    setGradient(p.u, TEXELS, 0, (view.x - view.basex) * TEXELS / h)
    setGradient(p.v, 0, TEXELS, (view.y - view.basey) * TEXELS / h)
    p.mipScale = 0.3 / abs(h)
  end
  return p
end


local tempGrad = ffi.new("lovedos_grad[2]")

local function getSlopePlane(h, a, b, c, cx, cy)
  -- Plane through three corners of a floor or ceiling. Two pairs of them are
  -- each on one side of the cell
  local hx, hy
  if cornerX[a] ~= cornerX[b] and cornerY[a] == cornerY[b] then
    hx = (h[b] - h[a]) * (cornerX[b] - cornerX[a])
  else
    hx = (h[c] - h[b]) * (cornerX[c] - cornerX[b])
  end
  if cornerY[a] ~= cornerY[b] and cornerX[a] == cornerX[b] then
    hy = (h[b] - h[a]) * (cornerY[b] - cornerY[a])
  else
    hy = (h[c] - h[b]) * (cornerY[c] - cornerY[b])
  end
  -- Height of the plane above the camera, relative to it
  local d = h[b] + hx * (view.x - cx - cornerX[b]) + hy * (view.y - cy - cornerY[b]) - view.z
  if abs(d) < 1e-4 then d = 1e-4 end
  local k, p = 1 / d, tempPlane
  local ox, oy = (view.x - view.basex) * TEXELS, (view.y - view.basey) * TEXELS
  setGradient(p.i, -hx * k, -hy * k, k)
  setGradient(tempGrad[0], TEXELS, 0, 0)
  setGradient(tempGrad[1], 0, TEXELS, 0)
  p.u.o, p.v.o = ox * p.i.o + tempGrad[0].o, oy * p.i.o + tempGrad[1].o
  p.u.x, p.v.x = ox * p.i.x + tempGrad[0].x, oy * p.i.x + tempGrad[1].x
  p.u.y, p.v.y = ox * p.i.y + tempGrad[0].y, oy * p.i.y + tempGrad[1].y
  p.mipScale = 0
  p.key = d                           -- Height above the camera
  return p
end


local function getWallPlane(edge, pos)
  -- Walls along the grid lines x = pos (edges 1 and 3) or y = pos. u grows to
  -- the right as seen from the camera's side
  local p = wallPlanes[band(edge, 1) * 65 + pos]
  if p.stamp ~= view.stamp then
    local sign = edge <= 1 and TEXELS or -TEXELS
    p.stamp, p.mipScale = view.stamp, 0
    if band(edge, 1) == 1 then
      local d = pos - view.x
      if abs(d) < 1e-4 then d = 1e-4 end
      setGradient(p.i, 1 / d, 0, 0)
      setGradient(p.u, (view.y - view.basey) * sign / d, sign, 0)
      setGradient(p.v, -view.z * TEXELS / d, 0, -TEXELS)
    else
      local d = pos - view.y
      if abs(d) < 1e-4 then d = 1e-4 end
      setGradient(p.i, 0, 1 / d, 0)
      setGradient(p.u, sign, (view.x - view.basex) * sign / d, 0)
      setGradient(p.v, 0, -view.z * TEXELS / d, -TEXELS)
    end
  end
  return p
end


local function setFloorLight(l)
  poly.light, poly.lightu, poly.lightv = l[0], l[1] - l[0], l[3] - l[0]
  poly.lightuv = l[2] - l[1] - l[3] + l[0]
  setEven()
  poly.u0 = (cur.x - view.basex) * (TEXELS * 65536)
  poly.v0 = (cur.y - view.basey) * (TEXELS * 65536)
end


local surfaceVerts = ffi.new("lovedos_vert[4]")

local function drawSurface(h, light, tex, up)
  -- Draws the cell's floor (up = 1) or ceiling (up = -1)
  if tex == 0 then return end
  local v, skip = surfaceVerts, -1
  local flat = h[0] == h[1] and h[0] == h[2] and h[0] == h[3]
  if curCell.type >= DIAGONAL then skip = curCell.type - DIAGONAL end
  if flat and (view.z - h[0]) * up <= 0 then return end
  setTexture(tex, OPAQUE)
  setFloorLight(light)

  if flat or skip >= 0 or abs(h[0] + h[2] - h[1] - h[3]) < 0.004 then
    -- A single plane
    local first, n = skip >= 0 and skip + 1 or 0, skip >= 0 and 3 or 4
    for i = 0, n - 1 do
      local k = band(first + i, 3)
      setHeight(v[i], cur.gx[k], cur.gd[k], h[k])
    end
    if flat then
      polyPlane = getFloorPlane(h[0])
      poly.flatRows = 1
    else
      polyPlane = getSlopePlane(h, band(first, 3), band(first + 1, 3), band(first + 2, 3),
                                cur.x, cur.y)
      -- Is the camera on the visible side?
      if polyPlane.key * up > 0 then return end
      poly.flatRows = 0
    end
    drawOpen(v, n, cur.window)
  else
    -- Two triangles, 0 1 2 and 0 2 3, the closer one first
    local first = view.x - cur.x < view.y - cur.y
    for i = 0, 1 do
      local b = (i == 1) ~= first and 2 or 1
      setHeight(v[0], cur.gx[0], cur.gd[0], h[0])
      setHeight(v[1], cur.gx[b], cur.gd[b], h[b])
      setHeight(v[2], cur.gx[b + 1], cur.gd[b + 1], h[b + 1])
      if b == 1 then polyPlane = getSlopePlane(h, 0, 1, 2, cur.x, cur.y)
      else polyPlane = getSlopePlane(h, 2, 3, 0, cur.x, cur.y) end
      if polyPlane.key * up <= 0 then
        poly.flatRows = 0
        drawOpen(v, 3, cur.window)
      end
    end
  end
end


local function setWallLight(a, b, edge)
  -- From the light at the floor and the ceiling of both corners
  local c = curCell
  local bottom = (c.floor[a] + c.floor[b]) * 0.5
  local height = (c.ceil[a] + c.ceil[b]) * 0.5 - bottom
  local dl, dr = cur.lightCeil[a] - cur.lightFloor[a], cur.lightCeil[b] - cur.lightFloor[b]
  poly.light = cur.lightFloor[a]
  poly.lightu = cur.lightFloor[b] - cur.lightFloor[a]
  local ih = height > 0.01 and 1 / height or 0
  -- v grows downwards
  poly.lightv, poly.lightuv = -toInt(dl * ih), -toInt((dr - dl) * ih)
  setEven()
  poly.v0 = toInt(-bottom * (TEXELS * 65536))
  local u0 = edge == 0 and cur.x - view.basex or edge == 1 and cur.y - view.basey or
             edge == 2 and view.basex - cur.x - 1 or view.basey - cur.y - 1
  poly.u0 = u0 * (TEXELS * 65536)
end


local function wallPolygon(v, a, b, a0, b0, a1, b1)
  -- The part of the wall between the corners a and b above a0/b0 and below
  -- a1/b1. Returns false if there is none
  local xa, da, xb, db = cur.gx[a], cur.gd[a], cur.gx[b], cur.gd[b]
  if a1 <= a0 and b1 <= b0 then return false end
  if a1 < a0 or b1 < b0 then
    -- The lines cross
    local t = (a1 - a0) / ((a1 - a0) - (b1 - b0))
    local x, d, z = xa + (xb - xa) * t, da + (db - da) * t, a0 + (b0 - a0) * t
    if a1 < a0 then xa, da, a0, a1 = x, d, z, z
    else xb, db, b0, b1 = x, d, z, z end
  end
  setHeight(v[0], xa, da, a1)
  setHeight(v[1], xb, db, b1)
  setHeight(v[2], xb, db, b0)
  setHeight(v[3], xa, da, a0)
  return true
end


local wallVerts = ffi.new("lovedos_vert[4]")

local function edgePlane(e)
  return getWallPlane(e, band(e, 1) == 1 and cur.x + cornerX[e] or cur.y + cornerY[e])
end

local function drawWall(edge, tex, a0, b0, a1, b1)
  local a, b = edge, band(edge + 1, 3)
  if tex == 0 or not wallPolygon(wallVerts, a, b, a0, b0, a1, b1) then return end
  setTexture(tex, OPAQUE)
  setWallLight(a, b, edge)
  polyPlane = edgePlane(edge)
  poly.flatRows = 0
  drawOpen(wallVerts, 4, cur.window)
end


local function drawDiagonal()
  -- Seen from the open half, the corner before the solid one is on the left
  local c = curCell
  local k = c.type - DIAGONAL
  local a, b = band(k + 3, 3), band(k + 1, 3)
  local ox, oy = cur.x + cornerX[a] - view.x, cur.y + cornerY[a] - view.y
  local sx, sy = (cornerX[b] - cornerX[a]) / TEXELS, (cornerY[b] - cornerY[a]) / TEXELS
  -- Is the camera on the open side?
  if ox * sy - oy * sx <= 0 or c.diagTex == 0 then return end
  if not wallPolygon(wallVerts, a, b, c.floor[a], c.floor[b], c.ceil[a], c.ceil[b]) then return end
  setTexture(c.diagTex, OPAQUE)
  setWallLight(a, b, 0)
  poly.u0 = 0
  setPlane(tempPlane, ox, oy, -view.z, sx, sy, 0, 0, 0, -1 / TEXELS)
  polyPlane = tempPlane
  poly.flatRows = 0
  drawOpen(wallVerts, 4, cur.window)
end


local function addItem(kind, id, edge, box)
  if itemCount >= MAX_ITEMS then return end
  local saved = saveSpans(box)
  if saved < 0 then return end
  local it = items[itemCount]
  it.kind, it.id, it.edge, it.saved = kind, id, edge, saved
  it.cellx, it.celly = cur.x, cur.y
  ffi.copy(it.box, box, 16)
  itemCount = itemCount + 1
end


local cellBox = ffi.new("int[4]")
local center = ffi.new("lovedos_vert[1]")

local function addObject(id)
  -- Saves where the object is visible within its bounds on the screen
  local o, box, v = world.objects[id], cellBox, center[0]
  local r, h
  box[0], box[1], box[2], box[3] = 0, 0, view.width, view.height
  if o.kind == SPRITE then
    r, h = o.w * 0.5, o.h
    toView(v, o.x - view.x, o.y - view.y, o.z + h * 0.5 - view.z)
  else
    local m = getMesh(o.asset)
    if not m then return end
    r, h = m.radius * o.w, (m.top - m.bottom) * o.w
    toView(v, o.x - view.x, o.y - view.y, o.z + (m.top + m.bottom) * 0.5 * o.w - view.z)
  end
  r = sqrt(r * r + h * h * 0.25)
  if v.z < -r then return end
  if v.z > r + 0.05 then
    local iz, far = 1 / (v.z - r), 1 / (v.z + r)
    local x0 = view.cx + (v.x - r) * view.fx * (v.x > r and far or iz)
    local x1 = view.cx + (v.x + r) * view.fx * (v.x < -r and far or iz)
    local y0 = view.cy - (v.y + r) * view.fy * (v.y < -r and far or iz)
    local y1 = view.cy - (v.y - r) * view.fy * (v.y > r and far or iz)
    if x0 >= view.width or x1 <= 0 or y0 >= view.height or y1 <= 0 then return end
    if x0 > 0 then box[0] = floor(x0) end
    if y0 > 0 then box[1] = floor(y0) end
    if x1 < view.width - 1 then box[2] = floor(x1) + 1 end
    if y1 < view.height - 1 then box[3] = floor(y1) + 1 end
  end
  addItem(ITEM_OBJECT, id, 0, box)
end


local function addObjects()
  -- The objects in this cell, sorted by distance
  local ids, dists, count = {}, {}, 0
  local n = curCell.firstNode
  while n >= 0 do
    local id = nodeObject[n]
    local o = world.objects[id]
    if o.stamp ~= view.stamp and count < 64 then
      o.stamp = view.stamp
      local d = (o.x - view.x) * view.cosa + (o.y - view.y) * view.sina
      count = count + 1
      local i = count
      while i > 1 and dists[i - 1] > d do
        ids[i], dists[i] = ids[i - 1], dists[i - 1]
        i = i - 1
      end
      ids[i], dists[i] = id, d
    end
    n = nodeNext[n]
  end
  for i = 1, count do addObject(ids[i]) end
end


-- Cells still to be visited
local queueX, queueY = ffi.new("int[4096]"), ffi.new("int[4096]")
local queueHead, queueTail = 0, 0


local function enqueue(x, y, window)
  local c = world.cells[x + y * world.width]
  if c.stamp ~= view.stamp then
    c.stamp = view.stamp
    c.wx0, c.wy0, c.wx1, c.wy1 = window[0], window[1], window[2], window[3]
    queueX[queueTail], queueY[queueTail] = x, y
    queueTail = queueTail + 1
  else
    -- Also visible through another opening
    c.wx0, c.wy0 = min(c.wx0, window[0]), min(c.wy0, window[1])
    c.wx1, c.wy1 = max(c.wx1, window[2]), max(c.wy1, window[3])
  end
end


local function loadLight()
  -- Baked light plus the dynamic lights in reach
  local c = curCell
  for k = 0, 3 do
    cur.lightFloor[k], cur.lightCeil[k] = c.lightFloor[k], c.lightCeil[k]
  end
  if c.dynamic == 0 then return end
  for i = 0, world3d.MAX_DYNAMIC - 1 do
    if band(c.dynamic, lshift(1, i)) ~= 0 then
      local l = world.dynamic[i]
      local ir, b = 1 / (l.radius * l.radius), l.brightness * (NORMAL * 256)
      for k = 0, 3 do
        local dx, dy = cur.x + cornerX[k] - l.x, cur.y + cornerY[k] - l.y
        local d2, dz = dx * dx + dy * dy, c.floor[k] - l.z
        local d = 1 - (d2 + dz * dz) * ir
        if d > 0 then cur.lightFloor[k] = cur.lightFloor[k] + toInt(d * d * b) end
        dz = c.ceil[k] - l.z
        d = 1 - (d2 + dz * dz) * ir
        if d > 0 then cur.lightCeil[k] = cur.lightCeil[k] + toInt(d * d * b) end
      end
    end
  end
end


local cellVerts = ffi.new("lovedos_vert[4]")

local function visitEdge(c, e)
  -- The wall at this edge or the parts of it around the opening, a door, and
  -- the next cell
  local w, box, v = world, cellBox, cellVerts
  local a, b, na, nb = e, band(e + 1, 3), band(e + 3, 3), band(e + 2, 3)
  local nx, ny = cur.x + edgeDx[e], cur.y + edgeDy[e]
  local n = cell(w, nx, ny)
  local a0, b0, a1, b1 = c.floor[a], c.floor[b], c.ceil[a], c.ceil[b]
  if not n or not edgeOpen(n, nb) then return drawWall(e, c.wallTex[e], a0, b0, a1, b1) end

  if n.floor[na] > a0 or n.floor[nb] > b0 then
    local ta, tb = min(n.floor[na], a1), min(n.floor[nb], b1)
    drawWall(e, c.stepTex[e], a0, b0, ta, tb)
    a0, b0 = max(a0, ta), max(b0, tb)
  end
  if n.ceil[na] < a1 or n.ceil[nb] < b1 then
    local ta, tb = max(n.ceil[na], c.floor[a]), max(n.ceil[nb], c.floor[b])
    drawWall(e, c.wallTex[e], ta, tb, a1, b1)
    a1, b1 = min(a1, ta), min(b1, tb)
  end

  local door = getDoor(w, cur.x, cur.y, e)
  if door ~= 0 and w.doors[door].open < 1 then
    local d = w.doors[door]
    local da, db = a0 + (a1 - a0) * d.open, b0 + (b1 - b0) * d.open
    if d.masked ~= 0 then
      ffi.copy(box, cur.window, 16)
      if wallPolygon(v, a, b, da, db, a1, b1) and projectPolygon(v, 4, NEAR, box) > 0 then
        addItem(ITEM_DOOR, door, e, box)
      end
    else
      -- The texture moves with the door
      local t = getTexture(d.tex)
      local old = t and t.offsetv
      if t then t.offsetv = toInt(da * (TEXELS * 65536)) end
      drawWall(e, d.tex, da, db, a1, b1)
      if t then t.offsetv = old end
      a1, b1 = da, db
    end
  end
  if wallPolygon(v, a, b, a0, b0, a1, b1) then
    -- The next cell is visible through this opening. It can be extremely close
    -- to the camera
    ffi.copy(box, cur.window, 16)
    if projectPolygon(v, 4, 1e-4, box) > 0 then enqueue(nx, ny, box) end
  end
end


local function visitCell(x, y)
  local c = world.cells[x + y * world.width]
  if not windowOpen(c.wx0, c.wy0, c.wx1, c.wy1) then return end
  curCell = c
  cur.x, cur.y = x, y
  cur.window[0], cur.window[1], cur.window[2], cur.window[3] = c.wx0, c.wy0, c.wx1, c.wy1
  world.statCells = world.statCells + 1
  c.seen = 1
  setCorners()
  loadLight()

  -- Objects in this cell are in front of its walls
  if c.firstNode >= 0 then addObjects() end
  if c.waterTex ~= 0 then
    ffi.copy(cellBox, cur.window, 16)
    for k = 0, 3 do setHeight(cellVerts[k], cur.gx[k], cur.gd[k], c.water) end
    if projectPolygon(cellVerts, 4, NEAR, cellBox) > 0 then addItem(ITEM_WATER, 0, 0, cellBox) end
  end

  drawSurface(c.floor, cur.lightFloor, c.floorTex, 1)
  drawSurface(c.ceil, cur.lightCeil, c.ceilTex, -1)
  if c.type >= DIAGONAL then drawDiagonal() end

  -- Edges on the far side, as seen from the camera
  if view.y > y and edgeOpen(c, 0) then visitEdge(c, 0) end
  if view.x < x + 1 and edgeOpen(c, 1) then visitEdge(c, 1) end
  if view.y < y + 1 and edgeOpen(c, 2) then visitEdge(c, 2) end
  if view.x > x and edgeOpen(c, 3) then visitEdge(c, 3) end
end


------------------------------------------- Objects, water and see-through doors

local function spriteTexture(o, dx, dy)
  -- The texture showing the sprite from the direction dx, dy. Consecutive
  -- textures start with the front and go clockwise as seen from above
  if o.views <= 1 then return o.asset end
  local k = floor((math.atan2(dy, dx) - o.angle) * o.views / (2 * math.pi) + 0.5)
  return o.asset + k % o.views
end


local itemVerts = ffi.new("lovedos_vert[8]")

local function drawSprite(o, it)
  local tex = spriteTexture(o, view.x - o.x, view.y - o.y)
  local t = getTexture(tex)
  if not t then return end
  t = textures[t.frame]
  setTexture(tex, MASKED)
  local rx, ry, half, v = -view.sina, view.cosa, o.w * 0.5, itemVerts
  local px, py, pz = o.x - rx * half - view.x, o.y - ry * half - view.y, o.z + o.h - view.z
  setPlane(tempPlane, px, py, pz, rx * o.w / t.width, ry * o.w / t.width, 0,
           0, 0, -o.h / t.height)
  tempPlane.i.x = 0
  polyPlane = tempPlane
  poly.flatRows, poly.evenLight = 1, 1
  poly.light = o.bright ~= 0 and LIGHT_MAX * 2 or
               world3d.lightAt(world, o.x, o.y, o.z + o.h * 0.5)
  for i = 0, 3 do toView(v[i], px, py, pz) end
  v[1].x, v[2].x = v[1].x + o.w, v[2].x + o.w
  for i = 2, 3 do
    v[i].y, v[i].z = v[i].y - o.h * view.cosp, v[i].z - o.h * view.sinp
  end
  -- Sprites have a different resolution than walls
  local k, m0, m1, m2 = o.w * TEXELS / t.width, view.mipz[0], view.mipz[1], view.mipz[2]
  view.mipz[0], view.mipz[1], view.mipz[2] = m0 * k, m1 * k, m2 * k
  drawSaved(v, 4, it)
  view.mipz[0], view.mipz[1], view.mipz[2] = m0, m1, m2
end


local modelVerts = ffi.new("lovedos_vert[256]")

local function drawModel(o, it)
  local m = getMesh(o.asset)
  if not m then return end
  local ca, sa, scale = math.cos(o.angle) * o.w, math.sin(o.angle) * o.w, o.w
  local ox, oy, oz = o.x - view.x, o.y - view.y, o.z - view.z

  local function rotate(p, i)
    return p[i] * ca - p[i + 1] * sa, p[i] * sa + p[i + 1] * ca, p[i + 2] * scale
  end

  for i = 0, m.vertCount - 1 do
    local x, y, z = rotate(m.verts, i * 3)
    toView(modelVerts[i], x + ox, y + oy, z + oz)
  end
  -- Faces towards the camera, the farthest first
  local order, dists, count = {}, {}, 0
  for _, f in ipairs(m.faces) do
    local nx, ny, nz = rotate(f.normal, 0)
    local px, py, pz = rotate(m.verts, f[1] * 3)
    if nx * (px + ox) + ny * (py + oy) + nz * (pz + oz) < 0 then
      local d = 0
      for k = 1, #f do d = d + modelVerts[f[k]].z end
      d = d / #f
      count = count + 1
      local k = count
      while k > 1 and dists[k - 1] < d do
        order[k], dists[k] = order[k - 1], dists[k - 1]
        k = k - 1
      end
      order[k], dists[k] = f, d
    end
  end
  local light = o.bright ~= 0 and LIGHT_MAX * 2 or
                world3d.lightAt(world, o.x, o.y, o.z + (m.top + m.bottom) * 0.5 * o.w)
  for i = 1, count do
    local f = order[i]
    local px, py, pz = rotate(f.origin, 0)
    local sx, sy, sz = rotate(f.s, 0)
    local tx, ty, tz = rotate(f.t, 0)
    local nx, ny, nz = rotate(f.normal, 0)
    setPlane(tempPlane, px + ox, py + oy, pz + oz, sx, sy, sz, tx, ty, tz)
    for k = 1, #f do itemVerts[k - 1] = modelVerts[f[k]] end
    setTexture(f.tex, MASKED)
    polyPlane = tempPlane
    poly.flatRows, poly.evenLight = 0, 1
    -- Shading: brightest from above and the north west
    poly.light = o.bright ~= 0 and light or
                 trunc(light * (0.8 + (0.2 * nz - 0.12 * nx - 0.07 * ny) / scale))
    drawSaved(itemVerts, #f, it)
  end
end


local function drawItem(it)
  if it.kind == ITEM_OBJECT then
    local o = world.objects[it.id]
    if o.kind == SPRITE then drawSprite(o, it) else drawModel(o, it) end
    return
  end
  local c, v = cell(world, it.cellx, it.celly), itemVerts
  curCell = c
  cur.x, cur.y = it.cellx, it.celly
  setCorners()
  loadLight()
  if it.kind == ITEM_WATER then
    for k = 0, 3 do setHeight(v[k], cur.gx[k], cur.gd[k], c.water) end
    setTexture(c.waterTex, BLEND)
    setFloorLight(cur.lightFloor)
    polyPlane = getFloorPlane(c.water)
    poly.flatRows = 1
    drawSaved(v, 4, it)
  else
    local d, e = world.doors[it.id], it.edge
    local a, b, na, nb = e, band(e + 1, 3), band(e + 3, 3), band(e + 2, 3)
    local n = cell(world, cur.x + edgeDx[e], cur.y + edgeDy[e])
    local a0, b0 = max(c.floor[a], n.floor[na]), max(c.floor[b], n.floor[nb])
    local a1, b1 = min(c.ceil[a], n.ceil[na]), min(c.ceil[b], n.ceil[nb])
    local da = a0 + (a1 - a0) * d.open
    if not wallPolygon(v, a, b, da, b0 + (b1 - b0) * d.open, a1, b1) then return end
    setTexture(d.tex, MASKED)
    poly.offsetv = poly.offsetv + toInt(da * (TEXELS * 65536))
    setWallLight(a, b, e)
    polyPlane = edgePlane(e)
    poly.flatRows = 0
    drawSaved(v, 4, it)
  end
end


------------------------------------------------------------------------- Frame

local function awayFromGrid(x)
  -- Exactly on the line between two cells it isn't clear which one the camera
  -- is in
  return abs(x - toInt(x)) < 1e-3 and toInt(x) + 1e-3 or x
end


local function setCamera(w, width, height, detail)
  local v = view
  world = w
  v.width, v.height, v.stamp = width, height, v.stamp + 1
  v.x, v.y, v.z = awayFromGrid(w.camx), awayFromGrid(w.camy), w.camz
  v.basex, v.basey = band(trunc(v.x), -4), band(trunc(v.y), -4)
  v.sina, v.cosa = math.sin(w.yaw), math.cos(w.yaw)
  v.sinp, v.cosp = math.sin(w.pitch), math.cos(w.pitch)
  v.fwd[0], v.fwd[1], v.fwd[2] = v.cosa * v.cosp, v.sina * v.cosp, v.sinp
  v.right[0], v.right[1], v.right[2] = -v.sina, v.cosa, 0
  v.up[0], v.up[1], v.up[2] = -v.cosa * v.sinp, -v.sina * v.sinp, v.cosp
  v.cx, v.cy = width * 0.5, height * 0.5
  -- Pixels are 1.2 times as high as wide on a 4:3 screen
  local f = width * detail * 0.5 / math.tan(w.fov * 0.5)
  v.fx, v.fy = f / detail, f / (1.2 * detail)
  v.fx16, v.fy16, v.cx16, v.cy16 = v.fx * 16, v.fy * 16, v.cx * 16, v.cy * 16
  v.ifx, v.ify = 1 / v.fx, 1 / v.fy
  v.torch, v.fog = w.torch * NORMAL * 256, w.fog * NORMAL * 256
  -- Distances from which the smaller textures are used
  for i = 0, MIPS - 1 do v.mipz[i] = 1.5 * lshift(1, i) * f / TEXELS end
end


local function isPassage(w, x, y, edge)
  -- Can something be in this cell and the next one at the same time?
  local c, n = cell(w, x, y), cell(w, x + edgeDx[edge], y + edgeDy[edge])
  if not c or not n or not edgeOpen(c, edge) or not edgeOpen(n, band(edge + 2, 3)) then
    return false
  end
  local door = getDoor(w, x, y, edge)
  return door == 0 or w.doors[door].open > 0
end


local function isConnected(w, x0, y0, x1, y1)
  local ex, ey = x1 > x0 and 1 or 3, y1 > y0 and 2 or 0
  if abs(x1 - x0) > 1 or abs(y1 - y0) > 1 then return true end
  if x0 == x1 then return y0 == y1 or isPassage(w, x0, y0, ey) end
  if y0 == y1 then return isPassage(w, x0, y0, ex) end
  return isPassage(w, x0, y0, ex) and isPassage(w, x1, y0, ey) or
         isPassage(w, x0, y0, ey) and isPassage(w, x0, y1, ex)
end


local function linkObjects(w)
  -- Adds the objects to the lists of all cells they are in
  local count = 0
  for i = 0, w.width * w.height - 1 do w.cells[i].firstNode = -1 end
  for i, o in ipairs(w.objects) do
    local cx, cy, r = trunc(o.x), trunc(o.y), o.w * 0.5
    local visible = o.kind ~= FREE and o.hidden == 0 and cell(w, cx, cy)
    if visible and o.kind == MODEL then
      local m = getMesh(o.asset)
      if m then r = m.radius * o.w else visible = nil end
    end
    if visible then
      for y = trunc(o.y - r), trunc(o.y + r) do
        for x = trunc(o.x - r), trunc(o.x + r) do
          local c = cell(w, x, y)
          if c and c.type ~= SOLID and count < MAX_NODES then
            -- Not through walls or floors
            if x == cx and y == cy or not (c.floor[0] > o.z + 0.5 or c.ceil[0] < o.z or
                                           not isConnected(w, cx, cy, x, y)) then
              nodeObject[count], nodeNext[count] = i, c.firstNode
              c.firstNode, count = count, count + 1
            end
          end
        end
      end
    end
  end
end


local half = ffi.new("uint8_t[?]", MAX_COLS / 2 * (MAX_ROWS / 2))   -- For low detail
local fullWindow = ffi.new("int[4]")


function render3d.draw(w, canvas, x, y, width, height)
  -- The view has to be within the canvas
  if x < 0 then width, x = width + x, 0 end
  if y < 0 then height, y = height + y, 0 end
  width = min(width, canvas.width - x, MAX_COLS)
  height = min(height, canvas.height - y, MAX_ROWS)
  if width < 2 or height < 1 or not getTexture(1) then return end

  textures3d.updateColormap()
  initDither()
  local detail = detailMode
  if detail == 2 then
    -- Half the resolution; the pixels are doubled below
    width, height = width - width % 2, height - height % 2
    if height == 0 then return end
    viewBuf, viewStart, view.pitch = half, 0, MAX_COLS / 2
  else
    viewBuf, viewStart, view.pitch = canvas.data, x + y * canvas.width, canvas.width
  end
  setCamera(w, width / detail, height / detail, detail)

  initSpans()
  arenaUsed, itemCount, queueHead, queueTail = 0, 0, 0, 0
  w.statCells, statPolys, statSpans, statPixels = 0, 0, 0, 0
  linkObjects(w)
  world3d.spreadDynamic(w)

  fullWindow[2], fullWindow[3] = view.width, view.height
  local cx, cy = floor(view.x), floor(view.y)
  local c = cell(w, cx, cy)
  if c and c.type ~= SOLID then enqueue(cx, cy, fullWindow) end
  while queueHead < queueTail and openRows > 0 do
    queueHead = queueHead + 1
    visitCell(queueX[queueHead - 1], queueY[queueHead - 1])
  end

  -- Whatever is still open has nothing to show, eg. missing textures
  for row = 0, view.height - 1 do
    local s = rowSpans[row]
    while s >= 0 do
      ffi.fill(viewBuf + viewStart + row * view.pitch + spanX0[s], spanX1[s] - spanX0[s],
               colormap[0])
      s = spanNext[s]
    end
  end
  for i = itemCount - 1, 0, -1 do drawItem(items[i]) end
  w.statPolys, w.statSpans, w.statPixels = statPolys, statSpans, statPixels

  if detail == 2 then
    for row = 0, height - 1 do
      local src, dst = floor(row / 2) * view.pitch, x + (y + row) * canvas.width
      for i = 0, width - 1 do canvas.data[dst + i] = half[src + rshift(i, 1)] end
    end
  end
end


------------------------------------------------ Between the screen and the world

local function focalLength(w, width) return width * 0.5 / math.tan(w.fov * 0.5) end


function render3d.screenRay(w, sx, sy, width, height)
  -- Direction of the ray through a pixel of a view of the given size
  local f = focalLength(w, width)
  local a, b = (sx - width * 0.5) / f, (height * 0.5 - sy) * 1.2 / f
  local ca, sa = math.cos(w.yaw), math.sin(w.yaw)
  local cp, sp = math.cos(w.pitch), math.sin(w.pitch)
  local x = ca * cp - sa * a - ca * sp * b
  local y = sa * cp + ca * a - sa * sp * b
  local z = sp + cp * b
  local len = sqrt(x * x + y * y + z * z)
  return x / len, y / len, z / len
end


function render3d.project(w, width, height, x, y, z)
  -- Returns nothing if the position is behind the camera
  local f = focalLength(w, width)
  local ca, sa = math.cos(w.yaw), math.sin(w.yaw)
  local cp, sp = math.cos(w.pitch), math.sin(w.pitch)
  x, y, z = x - w.camx, y - w.camy, z - w.camz
  local d = x * ca + y * sa
  local depth = d * cp + z * sp
  if depth < NEAR then return end
  return width * 0.5 + (y * ca - x * sa) * f / depth,
         height * 0.5 - (z * cp - d * sp) * f / (1.2 * depth), depth
end


function world3d.spriteHit(o, u, v, dirx, diry)
  -- Is the sprite's pixel at u, v (0 to 1) opaque?
  local t = getTexture(spriteTexture(o, -dirx, -diry))
  if not t then return false end
  t = textures[t.frame]
  local x, y = floor(u * t.width), floor(v * t.height)
  if x < 0 or y < 0 or x >= t.width or y >= t.height then return false end
  return t.mip[0][x + y * 256] ~= 0
end


return render3d
