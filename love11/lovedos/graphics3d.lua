--
-- love.graphics3d and World3D, a port of src/modules/l_graphics3d.c
--

local ffi = require("ffi")
local object = require("lovedos.object")
local graphics = require("lovedos.graphics")
local world3d = require("lovedos.world3d")
local render3d = require("lovedos.render3d")
local num, trunc, option, floor, sqrt = object.num, object.trunc, object.option, math.floor, math.sqrt

local World3D = object.class("World3D")
local W, g3 = World3D, {}


-- Positions have the precision they have in LoveDOS
local single = ffi.new("float[1]")
local function fnum(v, i, default)
  single[0] = num(v, i, default)
  return single[0]
end


local edges = { north = 0, east = 1, south = 2, west = 3 }
local edgeNames = { [0] = "north", "east", "south", "west", "diagonal" }
local cellTypes = { solid = 0, open = 1, nw = 2, ne = 3, se = 4, sw = 5 }
local typeNames = {}
for name, i in pairs(cellTypes) do typeNames[i] = name end


local function findCell(w, x, y)
  return world3d.cell(w, floor(num(x, 1)), floor(num(y, 2)))
end

local function checkCell(w, x, y)
  local c = findCell(w, x, y)
  if not c then error("bad argument #1 (outside of the world)", 3) end
  return c
end

local function checkTexture(id, i)
  -- 0 is allowed and means that nothing is drawn
  id = num(id, i)
  if id ~= 0 and not render3d.getTexture(id) then
    error(("bad argument #%d (bad texture)"):format(i), 3)
  end
  return id
end

local function checkObject(w, id)
  local o = w.objects[num(id, 1)]
  if not o or o.kind == world3d.FREE then error("bad argument #1 (bad object)", 3) end
  return o
end

local function checkDoor(w, id)
  return w.doors[num(id, 1)] or error("bad argument #1 (bad door)", 3)
end


------------------------------------------------------------------------- Cells

function W:getDimensions() return self.width, self.height end

function W:setCell(x, y, kind, low, high)
  local c = checkCell(self, x, y)
  c.type = cellTypes[option(kind, 3, cellTypes)]
  if low ~= nil then
    low = num(low, 4)
    high = num(high, 5, low + 1)
    for i = 0, 3 do c.floor[i], c.ceil[i] = low, high end
  end
end

function W:getCell(x, y)
  local c = findCell(self, x, y)
  return typeNames[c and c.type or 0]
end

local function setHeights(h, a, b, c, d)
  h[0] = num(a, 3)
  h[1], h[2], h[3] = num(b, 4, h[0]), num(c, 5, h[0]), num(d, 6, h[0])
end
function W:setFloor(x, y, ...) setHeights(checkCell(self, x, y).floor, ...) end
function W:setCeiling(x, y, ...) setHeights(checkCell(self, x, y).ceil, ...) end

local function getHeight(self, x, y, heights)
  x, y = fnum(x, 1), fnum(y, 2)
  local c = findCell(self, x, y)
  if not c or c.type == world3d.SOLID then return end
  return world3d.planeAt(c[heights], x - floor(x), y - floor(y))
end
function W:getFloor(x, y) return getHeight(self, x, y, "floor") end
function W:getCeiling(x, y) return getHeight(self, x, y, "ceil") end

function W:setTextures(x, y, floorTex, ceilTex, wall, step)
  local c = checkCell(self, x, y)
  c.floorTex, c.ceilTex = checkTexture(floorTex, 3), checkTexture(ceilTex, 4)
  c.diagTex = checkTexture(wall, 5)
  step = step ~= nil and checkTexture(step, 6) or c.diagTex
  for i = 0, 3 do c.wallTex[i], c.stepTex[i] = c.diagTex, step end
end

function W:setWall(x, y, edge, tex, step)
  local c = checkCell(self, x, y)
  tex = checkTexture(tex, 4)
  if edge == "diagonal" then c.diagTex = tex return end
  edge = edges[option(edge, 3, edges)]
  c.wallTex[edge] = tex
  if step ~= nil then c.stepTex[edge] = checkTexture(step, 5) end
end

function W:setWater(x, y, height, tex)
  local c = checkCell(self, x, y)
  c.waterTex = 0
  if height == nil then return end
  c.water = num(height, 3)
  c.waterTex = checkTexture(tex, 4)
end

function W:getWater(x, y)
  local c = findCell(self, x, y)
  if c and c.waterTex ~= 0 then return c.water end
end

function W:isSeen(x, y)
  local c = findCell(self, x, y)
  return c ~= nil and c.seen ~= 0
end
function W:setSeen(x, y, seen) checkCell(self, x, y).seen = seen and 1 or 0 end


------------------------------------------------------------------------- Doors

function W:setDoor(x, y, edge, tex, masked)
  checkCell(self, x, y)
  local id = world3d.setDoor(self, floor(x), floor(y), edges[option(edge, 3, edges)],
                             checkTexture(tex, 4), masked)
  if id == 0 then error("could not add door", 2) end
  return id
end

function W:setDoorOpen(door, open)
  checkDoor(self, door).open = math.max(0, math.min(1, num(open, 2)))
end
function W:getDoorOpen(door) return checkDoor(self, door).open end


------------------------------------------------------------------------- Light

local function setLight(l, x, y, z, radius, brightness)
  radius = num(radius, 5)
  if radius <= 0 then error("radius must be larger than 0", 3) end
  l.x, l.y, l.z, l.radius = num(x, 1), num(y, 2), num(z, 3), radius
  l.brightness = num(brightness, 6, 1)
end

function W:addLight(...)
  local l = ffi.new("lovedos_light")
  setLight(l, ...)
  self.lights[#self.lights + 1] = l
end
function W:clearLights() self.lights = {} end
function W:bakeLights(ambient) world3d.bake(self, num(ambient, 1, 0)) end

function W:setDynamicLight(index, x, ...)
  index = num(index, 1) - 1
  if index < 0 or index >= world3d.MAX_DYNAMIC then error("bad argument #1 (bad index)", 2) end
  self.dynamic[index].brightness = 0
  if x ~= nil then setLight(self.dynamic[index], x, ...) end
end

function W:setTorch(brightness) self.torch = num(brightness, 1) end
function W:setFog(density) self.fog = num(density, 1) end
function W:getLight(x, y, z)
  return world3d.lightAt(self, fnum(x, 1), fnum(y, 2), fnum(z, 3)) / world3d.NORMAL_LIGHT
end


----------------------------------------------------------------------- Objects

local function newObject(self, kind, asset, x, y, z)
  local id = 1
  while self.objects[id] and self.objects[id].kind ~= world3d.FREE do id = id + 1 end
  local o = ffi.new("lovedos_object")
  o.kind, o.views, o.asset, o.x, o.y, o.z = kind, 1, asset, x, y, z
  self.objects[id] = o
  return id, o
end

function W:newSprite(tex, x, y, z, width, height, views)
  tex, x, y, z = checkTexture(tex, 1), num(x, 2), num(y, 3), num(z, 4)
  width, height, views = num(width, 5), num(height, 6), num(views, 7, 1)
  if width <= 0 then error("bad argument #5 (width must be larger than 0)", 2) end
  if height <= 0 then error("bad argument #6 (height must be larger than 0)", 2) end
  if views < 1 or views > 64 then error("bad argument #7 (bad number of views)", 2) end
  local id, o = newObject(self, world3d.SPRITE, tex, x, y, z)
  o.w, o.h, o.views = width, height, views
  return id
end

function W:newModel(mesh, x, y, z, angle, scale)
  mesh, x, y, z = num(mesh, 1), num(x, 2), num(y, 3), num(z, 4)
  angle, scale = num(angle, 5, 0), num(scale, 6, 1)
  if not render3d.getMesh(mesh) then error("bad argument #1 (bad mesh)", 2) end
  if scale <= 0 then error("bad argument #6 (scale must be larger than 0)", 2) end
  local id, o = newObject(self, world3d.MODEL, mesh, x, y, z)
  o.angle, o.w = angle, scale
  return id
end

function W:removeObject(id) checkObject(self, id).kind = world3d.FREE end

function W:setPosition(id, x, y, z)
  local o = checkObject(self, id)
  o.x, o.y, o.z = num(x, 2), num(y, 3), num(z, 4, o.z)
end
function W:getPosition(id)
  local o = checkObject(self, id)
  return o.x, o.y, o.z
end
function W:setAngle(id, angle) checkObject(self, id).angle = num(angle, 2) end
function W:setSize(id, width, height)
  local o = checkObject(self, id)
  width = num(width, 2)
  height = num(height, 3, width)
  if width <= 0 or height <= 0 then error("the size must be larger than 0", 2) end
  o.w, o.h = width, height
end
function W:setTexture(id, tex)
  local o = checkObject(self, id)
  tex = checkTexture(tex, 2)
  if o.kind ~= world3d.SPRITE then error("bad argument #1 (not a sprite)", 2) end
  o.asset = tex
end
function W:setVisible(id, visible) checkObject(self, id).hidden = visible and 0 or 1 end
function W:setBright(id, bright) checkObject(self, id).bright = bright and 1 or 0 end
function W:setSolid(id, width, depth, height)
  local o = checkObject(self, id)
  o.sx, o.sy, o.sz = num(width, 2, 0) / 2, num(depth, 3, 0) / 2, num(height, 4, 0)
end


---------------------------------------------------------- Movement and picking

function W:move(x, y, z, dx, dy, radius, height, step, ignore)
  radius = fnum(radius, 6)
  if radius <= 0 then error("bad argument #6 (radius must be larger than 0)", 2) end
  local floorz, ceilz, free
  x, y, floorz, ceilz, free = world3d.move(
    self, fnum(x, 1), fnum(y, 2), fnum(z, 3), fnum(dx, 4), fnum(dy, 5), radius,
    fnum(height, 7), fnum(step, 8, 0), num(ignore, 9, 0))
  return fnum(x), fnum(y), floorz, ceilz, free
end


local function castRay(self, x, y, z, dx, dy, dz, distance, objects, ignore)
  local kind, dist, id, cx, cy, edge =
    world3d.raycast(self, x, y, z, dx, dy, dz, distance, objects, ignore)
  if not kind then return end
  return kind, dist, x + dx * dist, y + dy * dist, z + dz * dist,
         (kind == "object" or kind == "door") and id or nil, cx, cy,
         (kind == "wall" or kind == "door") and edgeNames[edge] or nil
end

function W:raycast(x, y, z, dx, dy, dz, distance, objects, ignore)
  x, y, z = fnum(x, 1), fnum(y, 2), fnum(z, 3)
  dx, dy, dz = num(dx, 4), num(dy, 5), num(dz, 6)
  local len = sqrt(dx * dx + dy * dy + dz * dz)
  if len <= 0 then error("bad argument #4 (bad direction)", 2) end
  return castRay(self, x, y, z, dx / len, dy / len, dz / len, num(distance, 7),
                 objects and true or false, num(ignore, 8, 0))
end

function W:pick(x, y, width, height, distance)
  local dx, dy, dz = render3d.screenRay(self, num(x, 1), num(y, 2), num(width, 3), num(height, 4))
  return castRay(self, self.camx, self.camy, self.camz, dx, dy, dz, num(distance, 5, 100), true, 0)
end

function W:project(x, y, z, width, height)
  return render3d.project(self, num(width, 4), num(height, 5), num(x, 1), num(y, 2), num(z, 3))
end


----------------------------------------------------------------------- Drawing

function W:setCamera(x, y, z, yaw, pitch, fov)
  pitch, fov = fnum(pitch, 5, 0), fnum(fov, 6, self.fov)
  if fov < 0.0999 or fov > 2.8001 then error("bad argument #6 (bad field of view)", 2) end
  self.camx, self.camy, self.camz, self.yaw = fnum(x, 1), fnum(y, 2), fnum(z, 3), fnum(yaw, 4)
  self.pitch, self.fov = math.max(-1.5, math.min(1.5, pitch)), fov
end

function W:draw(x, y, width, height)
  local canvas = graphics.getCanvas()
  render3d.draw(self, canvas, floor(num(x, 1, 0)), floor(num(y, 2, 0)),
                trunc(num(width, 3, canvas.width)), trunc(num(height, 4, canvas.height)))
end

function W:getStats()
  return self.statCells, self.statPolys, self.statSpans, self.statPixels
end


--------------------------------------------------------------- love.graphics3d

function g3.newWorld(width, height)
  width, height = trunc(num(width, 1)), trunc(num(height, 2))
  if width < 1 or width > 64 then error("bad argument #1 (bad size)", 2) end
  if height < 1 or height > 64 then error("bad argument #2 (bad size)", 2) end
  local w = setmetatable({}, World3D)
  world3d.init(w, width, height)
  return w
end

function g3.newTexture(img, old)
  img = object.check(img, graphics.Image, 1)
  if old ~= nil and not render3d.getTexture(num(old, 2)) then
    error("bad argument #2 (bad texture)", 2)
  end
  local id, err = render3d.newTexture(img, old)
  if not id then error(err, 2) end
  return id
end

function g3.setTextureFrame(tex, frame)
  tex, frame = checkTexture(tex, 1), checkTexture(frame, 2)
  if tex == 0 or frame == 0 then error("bad texture", 2) end
  render3d.getTexture(tex).frame = frame
end

function g3.setTextureOffset(tex, u, v)
  local t = render3d.getTexture(num(tex, 1))
  if not t then error("bad argument #1 (bad texture)", 2) end
  -- Textures repeat at least every 256 pixels
  t.offsetu = trunc(math.fmod(num(u, 2), 256) * 65536)
  t.offsetv = trunc(math.fmod(num(v, 3), 256) * 65536)
end

function g3.prepareWater(tex)
  if not render3d.prepareBlend(num(tex, 1)) then error("bad argument #1 (bad texture)", 2) end
end

function g3.setShade(...)
  local _, r, g, b = graphics.checkColor(1, { 0, 0, 0 }, ...)
  render3d.setShade(r, g, b)
end
function g3.setGlow(...) render3d.setGlow((graphics.checkColor(1, nil, ...))) end
function g3.setFilter(filter)
  render3d.setFilter(option(filter, 1, { nearest = true, dither = true }, "dither") == "dither")
end
function g3.setDetail(detail)
  render3d.setDetail(option(detail, 1, { high = true, low = true }, "high") == "low" and 2 or 1)
end


-- Meshes

local function newFace(verts, vertCount, def)
  if type(def) ~= "table" then error("bad face", 0) end
  local f = {}
  if #def < 3 or #def > 8 then error("bad number of corners", 0) end
  for k = 1, #def do
    local v = tonumber(def[k]) or error("expected a number", 0)
    if v < 1 or v > vertCount then error("bad vertex", 0) end
    f[k] = trunc(v) - 1
  end
  f.tex = tonumber(def.texture) or 0
  if not render3d.getTexture(f.tex) then error("bad texture", 0) end

  local a, b, c = f[1] * 3, f[2] * 3, f[3] * 3
  local e1, e2 = {}, {}
  for k = 0, 2 do e1[k], e2[k] = verts[b + k] - verts[a + k], verts[c + k] - verts[a + k] end
  -- Outwards for clockwise corners, as y points south
  local nx, ny, nz = e1[1] * e2[2] - e1[2] * e2[1], e1[2] * e2[0] - e1[0] * e2[2],
                     e1[0] * e2[1] - e1[1] * e2[0]
  local len = sqrt(nx * nx + ny * ny + nz * nz)
  if len < 1e-9 then error("face without area", 0) end
  f.normal = ffi.new("float[3]", nx / len, ny / len, nz / len)

  local uv = {}
  if type(def.uv) == "table" then
    for k = 1, 6 do uv[k] = tonumber(def.uv[k]) or error("expected a number", 0) end
  else
    -- 64 pixels per unit with the first corner at 0, 0 and the texture
    -- horizontal along the first edge
    local l1 = sqrt(e1[0] * e1[0] + e1[1] * e1[1] + e1[2] * e1[2])
    local d = (e1[0] * e2[0] + e1[1] * e2[1] + e1[2] * e2[2]) / l1
    local l2 = e2[0] * e2[0] + e2[1] * e2[1] + e2[2] * e2[2] - d * d
    uv = { 0, 0, l1 * 64, 0, d * 64, sqrt(math.max(l2, 0)) * 64 }
  end
  -- Directions of u and v on the face
  local u1, v1, u2, v2 = uv[3] - uv[1], uv[4] - uv[2], uv[5] - uv[1], uv[6] - uv[2]
  local det = u1 * v2 - u2 * v1
  if math.abs(det) < 1e-6 then error("bad texture coordinates", 0) end
  f.s, f.t, f.origin = ffi.new("float[3]"), ffi.new("float[3]"), ffi.new("float[3]")
  for k = 0, 2 do
    f.s[k] = (e1[k] * v2 - e2[k] * v1) / det
    f.t[k] = (e2[k] * u1 - e1[k] * u2) / det
    f.origin[k] = verts[a + k] - f.s[k] * uv[1] - f.t[k] * uv[2]
  end
  return f
end

function g3.newMesh(vertices, faces)
  if type(vertices) ~= "table" then error("bad argument #1 (table expected)", 2) end
  if type(faces) ~= "table" then error("bad argument #2 (table expected)", 2) end
  local count = floor(#vertices / 3)
  if count < 3 or count > 256 then error("bad argument #1 (bad number of vertices)", 2) end
  if #faces < 1 or #faces > 128 then error("bad argument #2 (bad number of faces)", 2) end
  local m = { verts = ffi.new("float[?]", count * 3), vertCount = count, faces = {},
              radius = 0, top = -1e9, bottom = 1e9 }
  for i = 0, count * 3 - 1 do
    m.verts[i] = tonumber(vertices[i + 1]) or error("expected a number", 2)
  end
  for i = 0, count - 1 do
    local x, y, z = m.verts[i * 3], m.verts[i * 3 + 1], m.verts[i * 3 + 2]
    m.radius = math.max(m.radius, sqrt(x * x + y * y))
    m.top, m.bottom = math.max(m.top, z), math.min(m.bottom, z)
  end
  for i, def in ipairs(faces) do
    local ok, face = pcall(newFace, m.verts, count, def)
    if not ok then error(face, 2) end
    m.faces[i] = face
  end
  return render3d.newMesh(m) or error("too many meshes", 2)
end


return g3
