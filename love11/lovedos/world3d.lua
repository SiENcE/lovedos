--
-- The map of a 3D world: cells, light, rays and movement. A port of
-- src/world3d.c, where the ideas are explained; keep both the same.
--
-- Corners and edges of a cell are numbered clockwise from the north west
-- corner and the north edge.
--

local ffi = require("ffi")
local bit = require("bit")
local band, bor, lshift = bit.band, bit.bor, bit.lshift
local floor, sqrt, abs, min, max = math.floor, math.sqrt, math.abs, math.min, math.max

ffi.cdef [[
typedef struct {
  float floor[4], ceil[4];
  float water;
  uint16_t floorTex, ceilTex, waterTex, diagTex;
  uint16_t wallTex[4], stepTex[4];
  uint16_t lightFloor[4], lightCeil[4];
  uint16_t door[2];
  uint8_t type, seen, dynamic;
  int stamp, firstNode;
  int16_t wx0, wy0, wx1, wy1;
} lovedos_cell;

typedef struct {
  int tex, masked;
  float open;
  int x, y, edge;
} lovedos_door;

typedef struct {
  int kind, hidden, bright, views, asset;
  float x, y, z, w, h, angle, sx, sy, sz;
  int stamp;
} lovedos_object;

typedef struct { float x, y, z, radius, brightness; } lovedos_light;
]]

local SOLID, OPEN, DIAGONAL = 0, 1, 2     -- DIAGONAL + number of the solid corner
local FREE, SPRITE, MODEL = 0, 1, 2
local NORMAL_LIGHT, LIGHT_MAX = 24 * 256, 31 * 256
local MAX_DYNAMIC = 8

local world3d = {
  SOLID = SOLID, OPEN = OPEN, DIAGONAL = DIAGONAL,
  FREE = FREE, SPRITE = SPRITE, MODEL = MODEL,
  NORMAL_LIGHT = NORMAL_LIGHT, LIGHT_MAX = LIGHT_MAX, MAX_DYNAMIC = MAX_DYNAMIC,
  -- Set by render3d.lua
  spriteHit = nil, getMesh = nil,
}

local edgeDx = ffi.new("const int[4]", { 0, 1, 0, -1 })
local edgeDy = ffi.new("const int[4]", { -1, 0, 1, 0 })


function world3d.init(w, width, height)
  w.width, w.height = width, height
  w.cells = ffi.new("lovedos_cell[?]", width * height)
  for i = 0, width * height - 1 do
    local c = w.cells[i]
    for k = 0, 3 do
      c.ceil[k] = 1
      c.lightFloor[k], c.lightCeil[k] = NORMAL_LIGHT, NORMAL_LIGHT
    end
  end
  w.doors, w.objects, w.lights = {}, {}, {}
  w.dynamic = ffi.new("lovedos_light[?]", MAX_DYNAMIC)
  w.camx, w.camy, w.camz, w.yaw, w.pitch, w.fov = 0, 0, 0, 0, 0, 1.2
  w.torch, w.fog = 0, 0
  w.statCells, w.statPolys, w.statSpans, w.statPixels = 0, 0, 0, 0
end


local function cell(w, x, y)
  if x < 0 or y < 0 or x >= w.width or y >= w.height then return nil end
  return w.cells[x + y * w.width]
end
world3d.cell = cell


local function edgeOpen(c, edge)
  -- Is the cell not solid at this edge?
  if c.type == SOLID then return false end
  if c.type == OPEN then return true end
  local k = c.type - DIAGONAL
  return edge ~= k and edge ~= band(k + 3, 3)
end
world3d.edgeOpen = edgeOpen


local function doorSlot(w, x, y, edge)
  -- An edge shared by two cells belongs to the one it is the north or west
  -- edge of
  if edge == 1 then x, edge = x + 1, 3
  elseif edge == 2 then y, edge = y + 1, 0 end
  return cell(w, x, y), edge == 3 and 1 or 0, x, y, edge
end


local function getDoor(w, x, y, edge)
  local c, k = doorSlot(w, x, y, edge)
  return c and c.door[k] or 0
end
world3d.getDoor = getDoor


function world3d.setDoor(w, x, y, edge, tex, masked)
  local c, k
  c, k, x, y, edge = doorSlot(w, x, y, edge)
  if not c then return 0 end
  if c.door[k] == 0 then
    w.doors[#w.doors + 1] = ffi.new("lovedos_door")
    c.door[k] = #w.doors
  end
  local d = w.doors[c.door[k]]
  d.tex, d.masked, d.x, d.y, d.edge = tex, masked and 1 or 0, x, y, edge
  return c.door[k]
end


local function planeAt(h, fx, fy)
  -- Height at a position within a cell; surfaces are split into two triangles
  if fx > fy then return h[0] + (h[1] - h[0]) * fx + (h[2] - h[1]) * fy end
  return h[0] + (h[2] - h[3]) * fx + (h[3] - h[0]) * fy
end
world3d.planeAt = planeAt


local function inSolidHalf(c, fx, fy, margin)
  -- Is the position within `margin` of the solid half of a diagonal cell?
  local k, d = c.type - DIAGONAL, nil
  if k == 0 then d = fx + fy - 1
  elseif k == 1 then d = fy - fx
  elseif k == 2 then d = 1 - fx - fy
  elseif k == 3 then d = fx - fy
  else return c.type == SOLID end
  return d * 0.7071 < margin
end


-------------------------------------------------------------------------- Rays

local function clipSlab(from, dir, lo, hi, t0, t1)
  -- Limits the part t0 to t1 of a ray to the space between two planes
  if abs(dir) < 1e-6 then
    if from < lo or from > hi then return 1, 0 end
    return t0, t1
  end
  local a, b = (lo - from) / dir, (hi - from) / dir
  if a > b then a, b = b, a end
  return max(a, t0), min(b, t1)
end


local function hitObjects(w, x, y, z, dx, dy, dz, maxdist, ignore)
  -- Returns the closest object and its distance
  local found
  for i, o in ipairs(w.objects) do
    if o.kind == SPRITE and o.hidden == 0 and i ~= ignore then
      -- The sprite's plane faces against the ray's horizontal direction
      local len = sqrt(dx * dx + dy * dy)
      if len >= 1e-4 then
        local nx, ny = dx / len, dy / len
        local t = ((o.x - x) * nx + (o.y - y) * ny) / (dx * nx + dy * ny)
        if t > 0 and t < maxdist then
          local u = -(x + dx * t - o.x) * ny + (y + dy * t - o.y) * nx
          local h = z + dz * t - o.z
          if abs(u) <= o.w / 2 and h >= 0 and h <= o.h and
             world3d.spriteHit(o, u / o.w + 0.5, 1 - h / o.h, nx, ny) then
            maxdist, found = t, i
          end
        end
      end
    elseif o.kind == MODEL and o.hidden == 0 and i ~= ignore then
      -- Bounding box of the mesh
      local m = world3d.getMesh(o.asset)
      if m then
        local rx = o.sx > 0 and o.sx or m.radius * o.w * 0.7
        local ry = o.sy > 0 and o.sy or m.radius * o.w * 0.7
        local t0, t1 = clipSlab(x, dx, o.x - rx, o.x + rx, 0, maxdist)
        t0, t1 = clipSlab(y, dy, o.y - ry, o.y + ry, t0, t1)
        t0, t1 = clipSlab(z, dz, o.z + m.bottom * o.w, o.z + m.top * o.w, t0, t1)
        if t0 <= t1 and t0 > 0 then maxdist, found = t0, i end
      end
    end
  end
  return found, maxdist
end



local function raycast(w, x, y, z, dx, dy, dz, maxdist, objects, ignore)
  -- Follows a ray through the cells until it hits something or gets to
  -- `maxdist` (in multiples of the direction). Returns nil or the kind of hit,
  -- its distance, the object or door, the cell and the edge (4: diagonal)
  local cx, cy = floor(x), floor(y)
  local t, kind, dist, id, edge = 0, nil, maxdist, nil, 0
  local tdx = dx ~= 0 and abs(1 / dx) or 1e30
  local tdy = dy ~= 0 and abs(1 / dy) or 1e30
  local tx = dx == 0 and 1e30 or dx > 0 and (cx + 1 - x) * tdx or (x - cx) * tdx
  local ty = dy == 0 and 1e30 or dy > 0 and (cy + 1 - y) * tdy or (y - cy) * tdy

  while true do
    local c = cell(w, cx, cy)
    local alongx = tx < ty
    local t1, last, wall = alongx and tx or ty, false, false
    if alongx then edge = dx > 0 and 1 or 3 else edge = dy > 0 and 2 or 0 end
    if not c or c.type == SOLID then kind, dist = "wall", t break end
    if t1 > maxdist then t1, last = maxdist, true end

    -- Within the cell: compare the heights where the ray enters and leaves
    local x0, y0, z0 = x + dx * t - cx, y + dy * t - cy, z + dz * t
    local x1, y1, z1 = x + dx * t1 - cx, y + dy * t1 - cy, z + dz * t1
    local out = edge
    if c.type >= DIAGONAL then
      local s0, s1 = inSolidHalf(c, x0, y0, 0), inSolidHalf(c, x1, y1, 0)
      if s0 or s1 then
        -- Bisect to find where the ray meets the diagonal wall
        local a, b = t, t1
        if not s0 then
          for _ = 1, 12 do
            local m = (a + b) / 2
            if inSolidHalf(c, x + dx * m - cx, y + dy * m - cy, 0) then b = m else a = m end
          end
        end
        t1 = a
        x1, y1, z1 = x + dx * t1 - cx, y + dy * t1 - cy, z + dz * t1
        out, last, wall = 4, false, true
      end
    end
    local f0, f1 = planeAt(c.floor, x0, y0) - z0, planeAt(c.floor, x1, y1) - z1
    if f1 > 0 then
      kind, dist, edge = "floor", f0 >= 0 and t or t + (t1 - t) * (f0 / (f0 - f1)), out
      break
    end
    local c0, c1 = z0 - planeAt(c.ceil, x0, y0), z1 - planeAt(c.ceil, x1, y1)
    if c1 > 0 then
      kind, dist, edge = "ceiling", c0 >= 0 and t or t + (t1 - t) * (c0 / (c0 - c1)), out
      break
    end
    if last then break end
    dist = t1
    if wall then kind, edge = "wall", out break end

    -- Through the edge into the next cell
    local ex, ey = edgeDx[edge], edgeDy[edge]
    local n = cell(w, cx + ex, cy + ey)
    if not n or not edgeOpen(c, edge) or not edgeOpen(n, band(edge + 2, 3)) then
      kind = "wall"
      break
    end
    local low, high = planeAt(n.floor, x1 - ex, y1 - ey), planeAt(n.ceil, x1 - ex, y1 - ey)
    if z1 < low or z1 > high then kind = "wall" break end
    local door = getDoor(w, cx, cy, edge)
    if door ~= 0 then
      local d = w.doors[door]
      local bottom = max(low, planeAt(c.floor, x1, y1))
      local top = min(high, planeAt(c.ceil, x1, y1))
      -- Light passes a portcullis, but it can be clicked
      if z1 > bottom + (top - bottom) * d.open and (objects or d.masked == 0) then
        kind, id = "door", door
        break
      end
    end
    t = t1
    cx, cy = cx + ex, cy + ey
    if alongx then tx = tx + tdx else ty = ty + tdy end
  end

  if not kind then dist = maxdist end
  if objects then
    local found, d = hitObjects(w, x, y, z, dx, dy, dz, dist, ignore)
    if found then kind, id, dist = "object", found, d end
  end
  return kind, dist, id, cx, cy, edge
end
world3d.raycast = raycast


------------------------------------------------------------------------- Light

local function fall(l, x, y, z)
  -- Brightness of a light at a distance, smoothly reaching 0 at its radius
  local dx, dy, dz = x - l.x, y - l.y, z - l.z
  local d = (dx * dx + dy * dy + dz * dz) / (l.radius * l.radius)
  if d >= 1 then return 0 end
  d = 1 - d
  return l.brightness * d * d * NORMAL_LIGHT
end


local function clampLight(v)
  return v < 0 and 0 or v > LIGHT_MAX and LIGHT_MAX or floor(v)
end


local cornerX = ffi.new("const int[4]", { 0, 1, 1, 0 })
local cornerY = ffi.new("const int[4]", { 0, 0, 1, 1 })


local function bakeCell(w, c, x, y, acc, ambient)
  -- The light at the corners of the cell's floor and ceiling, with shadows
  for k = 0, 7 do
    -- The corner, moved slightly into the cell's open part
    local i = band(k, 3)
    local px = x + 0.5 + (cornerX[i] - 0.5) * 0.94
    local py = y + 0.5 + (cornerY[i] - 0.5) * 0.94
    if c.type >= DIAGONAL and i == c.type - DIAGONAL then px, py = x + 0.5, y + 0.5 end
    local pz = k < 4 and planeAt(c.floor, px - x, py - y) + 0.05
                     or planeAt(c.ceil, px - x, py - y) - 0.05
    local v = ambient * NORMAL_LIGHT
    for _, l in ipairs(w.lights) do
      local b = fall(l, px, py, pz)
      if b >= 32 and not raycast(w, l.x, l.y, l.z, px - l.x, py - l.y, pz - l.z, 0.999) then
        v = v + b
      end
    end
    acc[(x + y * w.width) * 8 + k] = v
  end
end


-- The cells around a grid point clockwise from the north west one, the corner
-- they have there and the edge towards the next one
local aroundX, aroundY = { -1, 0, 0, -1 }, { -1, -1, 0, 0 }
local cornerOf, edgeTo = { 2, 3, 0, 1 }, { 1, 2, 3, 0 }


local function joinPoint(w, acc, gx, gy, heights, lights, offset)
  -- Averages the light of the cells at a grid point which are open to each
  -- other
  local cs, group = {}, { 1, 2, 3, 4 }
  for k = 1, 4 do
    local c = cell(w, gx + aroundX[k], gy + aroundY[k])
    cs[k] = c and c.type ~= SOLID and c or false
  end
  for k = 1, 4 do
    local n = k % 4 + 1
    local a, b = cs[k], cs[n]
    if a and b and edgeOpen(a, edgeTo[k]) and edgeOpen(b, band(edgeTo[k] + 2, 3)) then
      local door = getDoor(w, gx + aroundX[k], gy + aroundY[k], edgeTo[k])
      if (door == 0 or w.doors[door].masked ~= 0) and
         abs(a[heights][cornerOf[k]] - b[heights][cornerOf[n]]) <= 0.3 then
        local old = group[n]
        for i = 1, 4 do if group[i] == old then group[i] = group[k] end end
      end
    end
  end
  for id = 1, 4 do
    local sum, n = 0, 0
    for k = 1, 4 do
      if cs[k] and group[k] == id then
        local i = gx + aroundX[k] + (gy + aroundY[k]) * w.width
        sum, n = sum + acc[i * 8 + offset + cornerOf[k]], n + 1
      end
    end
    for k = 1, 4 do
      if cs[k] and group[k] == id then cs[k][lights][cornerOf[k]] = clampLight(sum / n) end
    end
  end
end


function world3d.bake(w, ambient)
  local acc = ffi.new("float[?]", w.width * w.height * 8)
  for y = 0, w.height - 1 do
    for x = 0, w.width - 1 do
      local c = cell(w, x, y)
      if c.type ~= SOLID then bakeCell(w, c, x, y, acc, ambient) end
    end
  end
  for gy = 0, w.height do
    for gx = 0, w.width do
      joinPoint(w, acc, gx, gy, "floor", "lightFloor", 0)
      joinPoint(w, acc, gx, gy, "ceil", "lightCeil", 4)
    end
  end
end


local queueX, queueY = ffi.new("int[4096]"), ffi.new("int[4096]")

function world3d.spreadDynamic(w)
  -- Marks the cells each dynamic light gets to, spreading out from its own
  -- through open edges
  for i = 0, w.width * w.height - 1 do w.cells[i].dynamic = 0 end
  for i = 0, MAX_DYNAMIC - 1 do
    local l, mask = w.dynamic[i], lshift(1, i)
    local lx, ly = floor(l.x), floor(l.y)
    local c = cell(w, lx, ly)
    local head, tail = 0, 0
    if l.brightness > 0 and c and c.type ~= SOLID then
      c.dynamic = bor(c.dynamic, mask)
      queueX[0], queueY[0], tail = lx, ly, 1
    end
    while head < tail do
      local x, y = queueX[head], queueY[head]
      head = head + 1
      c = cell(w, x, y)
      for e = 0, 3 do
        local nx, ny = x + edgeDx[e], y + edgeDy[e]
        local n = cell(w, nx, ny)
        -- Only away from the light, which keeps it from turning back
        if n and abs(nx - lx) + abs(ny - ly) >= abs(x - lx) + abs(y - ly) and
           band(n.dynamic, mask) == 0 and edgeOpen(c, e) and edgeOpen(n, band(e + 2, 3)) then
          local dx, dy, r = nx + 0.5 - l.x, ny + 0.5 - l.y, l.radius + 0.71
          local door = getDoor(w, x, y, e)
          if dx * dx + dy * dy <= r * r and
             (door == 0 or w.doors[door].masked ~= 0 or w.doors[door].open >= 0.1) then
            n.dynamic = bor(n.dynamic, mask)
            queueX[tail], queueY[tail] = nx, ny
            tail = tail + 1
          end
        end
      end
    end
  end
end


local function bilinear(l, fx, fy)
  return (l[0] * (1 - fx) + l[1] * fx) * (1 - fy) + (l[3] * (1 - fx) + l[2] * fx) * fy
end


function world3d.lightAt(w, x, y, z)
  -- Light at any position, in 8.8 fixed point
  local cx, cy = floor(x), floor(y)
  local c = cell(w, cx, cy)
  if not c or c.type == SOLID then return 0 end
  local fx, fy = x - cx, y - cy
  local bottom, top = bilinear(c.lightFloor, fx, fy), bilinear(c.lightCeil, fx, fy)
  local f, t = planeAt(c.floor, fx, fy), planeAt(c.ceil, fx, fy)
  local v = bottom + (top - bottom) * (t > f and max(0, min(1, (z - f) / (t - f))) or 0)
  for i = 0, MAX_DYNAMIC - 1 do
    if band(c.dynamic, lshift(1, i)) ~= 0 then v = v + fall(w.dynamic[i], x, y, z) end
  end
  return clampLight(v)
end


---------------------------------------------------------------------- Movement

local function nearDiagonal(k, cx, cy, x, y, radius)
  -- Is the diagonal wall itself (not its extension beyond the cell) this
  -- close?
  local ax, bx = cx, cx + 1
  if k == 0 or k == 2 then ax, bx = bx, ax end
  local t = max(0, min(1, ((x - ax) * (bx - ax) + (y - cy)) / 2))
  local dx, dy = ax + (bx - ax) * t - x, cy + t - y
  return dx * dx + dy * dy < radius * radius
end


local function canStand(w, m, x, y)
  -- Checks all cells and solid objects touched by the mover at x, y and gets
  -- the floor and ceiling there
  local r2, ccx, ccy = m.radius * m.radius, floor(x), floor(y)
  local floorz, ceilz = -1e30, 1e30
  for cy = floor(y - m.radius), floor(y + m.radius) do
    for cx = floor(x - m.radius), floor(x + m.radius) do
      -- The cell's point closest to the mover
      local px, py = max(cx, min(cx + 1, x)), max(cy, min(cy + 1, y))
      if (px - x) * (px - x) + (py - y) * (py - y) < r2 then
        local c = cell(w, cx, cy)
        if not c or c.type == SOLID then return false end
        if c.type >= DIAGONAL and inSolidHalf(c, x - cx, y - cy, m.radius) and
           (ccx == cx and ccy == cy or
            nearDiagonal(c.type - DIAGONAL, cx, cy, x, y, m.radius)) then
          return false
        end
        local h = planeAt(c.floor, px - cx, py - cy)
        if h > m.z + m.step then return false end
        floorz = max(floorz, h)
        ceilz = min(ceilz, planeAt(c.ceil, px - cx, py - cy))
        -- Doors between the mover's own cell and this one
        if (cx ~= ccx) ~= (cy ~= ccy) then
          local door = getDoor(w, ccx, ccy, cx > ccx and 1 or cx < ccx and 3 or cy > ccy and 2 or 0)
          if door ~= 0 then
            ceilz = min(ceilz, c.floor[0] + (c.ceil[0] - c.floor[0]) * w.doors[door].open)
          end
        end
      end
    end
  end

  for i, o in ipairs(w.objects) do
    if o.kind ~= FREE and o.sz > 0 and i ~= m.ignore then
      local dx, dy = max(0, abs(x - o.x) - o.sx), max(0, abs(y - o.y) - o.sy)
      if dx * dx + dy * dy < r2 then
        if o.z + o.sz <= m.z + m.step then
          floorz = max(floorz, o.z + o.sz)      -- Walk on top of it
        elseif o.z >= m.z + m.height then
          ceilz = min(ceilz, o.z)
        else
          return false
        end
      end
    end
  end

  if ceilz - max(floorz, m.z) < m.height then return false end
  m.floorz, m.ceilz = floorz, ceilz
  return true
end


function world3d.move(w, x, y, z, dx, dy, radius, height, step, ignore)
  -- Moves a cylinder, sliding along what it bumps into. Returns the position,
  -- the floor, the ceiling and whether it could move all the way
  local m = { z = z, radius = radius, height = height, step = step, ignore = ignore,
              floorz = z, ceilz = z + height }
  local n, free = 1 + floor(sqrt(dx * dx + dy * dy) / (radius * 0.5)), true
  dx, dy = dx / n, dy / n
  canStand(w, m, x, y)

  local function try(mx, my)
    if mx == 0 and my == 0 or not canStand(w, m, x + mx, y + my) then return false end
    x, y = x + mx, y + my
    return true
  end

  for _ = 1, n do
    if canStand(w, m, x + dx, y + dy) then
      x, y = x + dx, y + dy
    else
      free = false
      -- Along the walls, starting with the main direction, or diagonal walls
      local moved
      if abs(dx) > abs(dy) then moved = try(dx, 0) or try(0, dy)
      else moved = try(0, dy) or try(dx, 0) end
      if not moved then
        local a, b = (dx + dy) / 2, (dx - dy) / 2
        if not (try(a, a) or try(b, -b)) then break end
      end
    end
  end
  canStand(w, m, x, y)
  return x, y, m.floorz, m.ceilz, free
end


return world3d
