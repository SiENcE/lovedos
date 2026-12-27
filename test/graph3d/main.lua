local t = require("testlib")
local g, g3 = love.graphics, love.graphics3d

local function checker(c1, c2)
  local img = g.newCanvas(64, 64)
  for y = 0, 63 do
    for x = 0, 63 do
      img:setPixel(x, y, unpack((math.floor(x / 8) + math.floor(y / 8)) % 2 == 0 and c1 or c2))
    end
  end
  return g3.newTexture(img)
end

local function pixel(c, x, y) return { c:getPixel(x, y) } end
local function is(p, c) return p[1] == c[1] and p[2] == c[2] and p[3] == c[3] end
local function either(p, a, b) return is(p, a) or is(p, b) end

local RED, DARKRED = { 255, 0, 0 }, { 200, 0, 0 }
local GREEN, DARKGREEN = { 0, 255, 0 }, { 0, 200, 0 }
local BLUE, DARKBLUE = { 0, 0, 255 }, { 0, 0, 200 }
local WHITE, YELLOW = { 255, 255, 255 }, { 255, 255, 0 }

local function newRoom(floor, ceil, wall, size)
  -- An open room surrounded by solid cells
  local w = g3.newWorld(size, size)
  for y = 1, size - 2 do
    for x = 1, size - 2 do
      w:setCell(x, y, "open", 0, 1)
      w:setTextures(x, y, floor, ceil, wall)
    end
  end
  return w
end

function love.load()
  local floor, ceil, wall = checker(RED, DARKRED), checker(BLUE, DARKBLUE), checker(GREEN, DARKGREEN)
  local c = g.newCanvas(160, 100)
  local w = newRoom(floor, ceil, wall, 9)
  local width, height = w:getDimensions()
  t.check("dimensions", width == 9 and height == 9)
  t.check("cell types", w:getCell(0, 0) == "solid" and w:getCell(1, 1) == "open")
  t.check("type", w:type() == "World3D")

  local function draw(x, y, z, yaw, pitch)
    w:setCamera(x, y, z, yaw, pitch or 0, 1.2)
    g.setCanvas(c)
    g.clear(255, 255, 255)
    w:draw()
    g.setCanvas()
  end
  local function covered()
    -- Every pixel has been drawn, by one of the room's surfaces
    local ok = true
    for y = 0, 99 do
      for x = 0, 159 do
        local p = pixel(c, x, y)
        if p[1] == 255 and p[2] == 255 or (p[1] or 0) + (p[2] or 0) + (p[3] or 0) < 200 then ok = false end
      end
    end
    return ok
  end

  -- In all directions there are walls in the middle, floor below and ceiling
  -- above, without gaps
  for i = 0, 15 do
    local a = i / 16 * 2 * math.pi
    draw(4.5, 4.5, 0.5, a)
    t.check("walls, floor and ceiling " .. i, either(pixel(c, 80, 50), GREEN, DARKGREEN)
            and either(pixel(c, 80, 98), RED, DARKRED) and either(pixel(c, 80, 1), BLUE, DARKBLUE))
    t.check("no gaps " .. i, covered())
    local _, _, _, pixels = w:getStats()
    t.check("no overdraw " .. i, pixels == 160 * 100)
  end
  for _, pitch in ipairs { -1.4, -0.7, 0.7, 1.4 } do
    draw(4.3, 4.6, 0.5, 0.4, pitch)
    t.check("no gaps with pitch " .. pitch, covered())
  end
  draw(4.3, 4.6, 0.5, 0.4, -1.4)
  t.check("looking down", either(pixel(c, 80, 50), RED, DARKRED))

  -- Perspective correct: the wall's texture changes where it should
  for _, yaw in ipairs { 0, 0.5, -0.6 } do
    draw(4.5, 4.5, 0.5, yaw)
    local good, all = 0, 0
    g3.setFilter("nearest")
    draw(4.5, 4.5, 0.5, yaw)
    for sx = 2, 158, 3 do
      for sy = 44, 56, 4 do
        local kind, dist, x, y, z = w:pick(sx + 0.5, sy + 0.5, 160, 100)
        local u = math.abs(x - 8) < 0.01 and y or math.abs(y - 1) < 0.01 and x or
                  math.abs(y - 8) < 0.01 and -x
        if kind == "wall" and u then
          local fu, fv = (u * 8) % 1, (-z * 8) % 1
          if fu > 0.15 and fu < 0.85 and fv > 0.15 and fv < 0.85 then
            local even = (math.floor(u * 8) + math.floor(-z * 8)) % 2 == 0
            all = all + 1
            if is(pixel(c, sx, sy), even and GREEN or DARKGREEN) then good = good + 1 end
          end
        end
      end
    end
    t.check("texture mapping " .. yaw, all > 40 and good / all > 0.97)
    g3.setFilter("dither")
  end

  -- project() is the inverse of pick()
  w:setCamera(4.5, 4.5, 0.5, 0.3, -0.2, 1.2)
  local kind, dist, x, y, z = w:pick(50, 60, 160, 100)
  local sx, sy, depth = w:project(x, y, z, 160, 100)
  t.check("project", t.near(sx, 50, 0.05) and t.near(sy, 60, 0.05) and depth > 0 and depth <= dist)
  t.check("project behind", w:project(4, 4, 0.5, 160, 100) == nil)

  -- Heights
  w:setCell(6, 4, "open", 0.5, 1)
  t.check("step is a wall", select(1, w:raycast(4.5, 4.5, 0.25, 1, 0, 0, 10)) == "wall")
  t.check("ray above step", select(3, w:raycast(4.5, 4.5, 0.75, 1, 0, 0, 10)) > 7.9)
  w:setFloor(5, 4, 0, 0.5, 0.5, 0)
  t.check("slope", t.near(w:getFloor(5.5, 4.5), 0.25, 1e-3) and t.near(w:getFloor(5.8, 4.2), 0.4, 1e-3))
  t.check("floor in solid", w:getFloor(0.5, 0.5) == nil)
  draw(3.5, 4.5, 0.6, 0)
  t.check("slope drawn", either(pixel(c, 80, 70), RED, DARKRED) and covered())

  -- Movement
  local function move(...) return w:move(...) end
  local mx, my, fl, ce, free = move(3.5, 2.5, 0, 0.5, 0, 0.25, 0.8, 0.3)
  t.check("move", free and t.near(mx, 4, 1e-4) and t.near(my, 2.5, 1e-4) and fl == 0 and ce == 1)
  mx, my, fl, ce, free = move(7.5, 2.5, 0, 0.6, 0.4, 0.25, 0.8, 0.3)
  t.check("slide", not free and mx <= 7.76 and my > 2.7)
  mx, my, fl = move(4.7, 4.5, 0, 0.8, 0, 0.1, 0.4, 0.3)
  t.check("up the slope", mx > 5.4 and fl > 0.2)
  mx, my = move(6.5, 3.5, 0, 0, 1, 0.1, 0.4, 0.3)
  t.check("too high", my < 4)
  w:setCell(2, 2, "nw", 0, 1)
  mx, my = move(3.2, 3.2, 0, -2, -2, 0.2, 0.8, 0.3)
  t.check("diagonal wall", mx + my > 5.25 and mx + my < 5.6)
  draw(4.5, 4.5, 0.5, math.pi * 1.25)
  t.check("diagonal wall drawn", either(pixel(c, 80, 50), GREEN, DARKGREEN) and covered())
  local k, _, hx, hy, _, _, _, _, edge = w:raycast(4.5, 4.5, 0.5, -1, -1, 0, 10)
  t.check("diagonal wall hit", k == "wall" and edge == "diagonal" and t.near(hx + hy, 5, 0.02))

  -- Doors
  local door = w:setDoor(4, 2, "south", checker(YELLOW, YELLOW))
  w:setCell(3, 2, "solid") w:setCell(5, 2, "solid")
  draw(4.5, 4.5, 0.5, -math.pi / 2)
  t.check("closed door", is(pixel(c, 80, 50), YELLOW))
  local k, _, _, _, _, id = w:pick(80, 50, 160, 100)
  t.check("pick door", k == "door" and id == door)
  mx, my = move(4.5, 3.5, 0, 0, -1, 0.2, 0.8, 0.3)
  t.check("blocked by door", my > 3)
  w:setDoorOpen(door, 1)
  draw(4.5, 4.5, 0.5, -math.pi / 2)
  t.check("open door", either(pixel(c, 80, 50), GREEN, DARKGREEN) and w:getDoorOpen(door) == 1)
  mx, my = move(4.5, 3.5, 0, 0, -1, 0.2, 0.8, 0.3)
  t.check("through door", my < 2.6)

  -- Objects
  local img = g.newCanvas(16, 16)
  for i = 1, 14 do for j = 4, 11 do img:setPixel(j, i, 255, 255, 0) end end
  local spr = w:newSprite(g3.newTexture(img), 2.5, 5.5, 0, 0.5, 0.8)
  w:setBright(spr, true)
  local function look()
    draw(4.5, 5.5, 0.4, math.pi)
    return is(pixel(c, 80, 50), YELLOW)
  end
  t.check("sprite", look())
  local k, d, _, _, _, id = w:pick(80, 50, 160, 100)
  t.check("pick sprite", k == "object" and id == spr and t.near(d, 2, 0.05))
  t.check("transparent", not is(pixel(c, 80 - 22, 50), YELLOW))
  w:setCell(3, 5, "open", 0.95, 1)
  t.check("hidden sprite", not look())
  w:setCell(3, 5, "open", 0, 1)
  w:setVisible(spr, false)
  t.check("invisible sprite", not look())
  w:setVisible(spr, true)
  w:setSolid(spr, 0.3, 0.3, 0.8)
  mx = move(3.5, 5.5, 0, -1, 0, 0.2, 0.8, 0.3)
  t.check("solid object", mx > 2.8 and mx < 3)
  local px, py, pz = w:getPosition(spr)
  t.check("position", px == 2.5 and py == 5.5 and pz == 0)
  w:removeObject(spr)
  t.check("removed", not look() and t.errors(w.setPosition, w, spr, 1, 1))

  local yellow = checker(YELLOW, YELLOW)
  local r, h = 0.2, 0.6
  local mesh = g3.newMesh({
    -r, -r, h, r, -r, h, r, r, h, -r, r, h, -r, -r, 0, r, -r, 0, r, r, 0, -r, r, 0
  }, {
    { 1, 2, 3, 4, texture = yellow }, { 2, 1, 5, 6, texture = yellow },
    { 3, 2, 6, 7, texture = yellow }, { 4, 3, 7, 8, texture = yellow },
    { 1, 4, 8, 5, texture = yellow, uv = { 0, 0, 16, 0, 16, 32 } },
  })
  local box = w:newModel(mesh, 2.5, 5.5, 0, 0.6)
  w:setBright(box, true)
  t.check("model", look())
  k, d, _, _, _, id = w:pick(80, 50, 160, 100)
  t.check("pick model", k == "object" and id == box)
  w:removeObject(box)
  t.check("bad mesh", t.errors(g3.newMesh, { 0, 0, 0 }, {}) and
          t.errors(g3.newMesh, { 0, 0, 0, 1, 0, 0, 0, 1, 0 }, { { 1, 2, 9, texture = yellow } }))

  -- Water; the palette needs colors for the mixture
  for _, v in ipairs { 127, 100 } do g.setColor(v, 0, 127) g.setColor(0, v, 127) end
  g.setColor(255, 255, 255)
  local water = checker(BLUE, BLUE)
  g3.prepareWater(water)
  w:setFloor(3, 5, -0.5)
  w:setWater(3, 5, -0.1, water)
  draw(4.5, 5.5, 0.5, math.pi, -0.6)
  local sx, sy = w:project(3.5, 5.5, -0.1, 160, 100)
  local p = pixel(c, math.floor(sx), math.floor(sy))
  t.check("water is translucent", (p[1] > 60 or p[2] > 60) and p[3] > 60)
  t.check("getWater", t.near(w:getWater(3.5, 5.5), -0.1, 1e-6) and w:getWater(4, 5) == nil)
  w:setWater(3, 5)
  t.check("no water", w:getWater(3, 5) == nil)
  w:setFloor(3, 5, 0)

  -- Light
  w:addLight(6.5, 6.5, 0.5, 3, 1)
  w:bakeLights(0.1)
  local near, far = w:getLight(6.5, 6.6, 0.1), w:getLight(1.5, 6.5, 0.1)
  t.check("baked light", near > 0.5 and t.near(far, 0.1, 0.02))
  w:clearLights() w:bakeLights(0)
  t.check("dark", w:getLight(6.5, 6.5, 0.1) == 0)
  draw(4.5, 4.5, 0.5, 0)
  local p = pixel(c, 80, 50)
  t.check("black", p[1] + p[2] + p[3] < 60)
  w:setDynamicLight(1, 7, 4.5, 0.5, 4, 1)
  draw(4.5, 4.5, 0.5, 0)
  local p = pixel(c, 80, 50)
  t.check("dynamic light", w:getLight(6.5, 5.5, 0.5) > 0.4 and p[1] + p[2] + p[3] > 60)
  w:setDynamicLight(1)
  w:setTorch(1)
  draw(4.5, 4.5, 0.5, 0)
  t.check("torch", pixel(c, 80, 98)[1] > 120)

  g3.setDetail("low")
  draw(4.5, 4.5, 0.5, 0.2)
  t.check("low detail", is(pixel(c, 80, 97), pixel(c, 81, 97)) and is(pixel(c, 20, 97), pixel(c, 21, 97)))
  g3.setDetail("high")

  -- A fresh room, as everything is lit fully before bakeLights()
  local yellow, white = checker(YELLOW, YELLOW), checker(WHITE, WHITE)
  local red, blue = checker(RED, RED), checker(BLUE, BLUE)
  local r = newRoom(floor, ceil, wall, 5)
  local old = w
  w = r
  r:setCeiling(2, 2, 2, 2, 3, 3)
  t.check("setCeiling", r:getCeiling(1.5, 1.5) == 1 and t.near(r:getCeiling(2.5, 2.5), 2.5, 1e-5)
          and r:getCeiling(0, 0) == nil)
  r:setWall(3, 2, "east", yellow)
  draw(1.5, 2.5, 0.5, 0)
  t.check("setWall", is(pixel(c, 80, 50), YELLOW) and either(pixel(c, 30, 50), GREEN, DARKGREEN))
  r:setCell(3, 1, "ne")
  r:setWall(3, 1, "diagonal", yellow)
  draw(2.5, 2.5, 0.5, -math.pi / 4)
  t.check("setWall diagonal", is(pixel(c, 80, 50), YELLOW))
  r:setCell(3, 1, "open")

  -- Changing objects and textures
  local id = r:newSprite(red, 3.2, 2.5, 0, 0.5, 1, 2)
  draw(1.5, 2.5, 0.5, 0)
  local first = pixel(c, 80, 50)
  r:setAngle(id, math.pi)
  draw(1.5, 2.5, 0.5, 0)
  t.check("setAngle", is(first, BLUE) and is(pixel(c, 80, 50), RED))
  r:setPosition(id, 3.2, 1.5)
  draw(1.5, 2.5, 0.5, 0)
  local x, y, z = r:getPosition(id)
  t.check("setPosition", is(pixel(c, 80, 50), YELLOW) and t.near(x, 3.2, 1e-5) and y == 1.5 and z == 0)
  r:setPosition(id, 3.2, 2.5)
  r:setSize(id, 0.5, 0.25)
  draw(1.5, 2.5, 0.5, 0)
  t.check("setSize", is(pixel(c, 80, 50), YELLOW))
  r:setSize(id, 0.5, 1)
  r:setTexture(id, white)
  r:setAngle(id, math.pi)
  draw(1.5, 2.5, 0.5, 0)
  t.check("setTexture", is(pixel(c, 80, 50), WHITE))
  g3.setTextureFrame(white, red)
  draw(1.5, 2.5, 0.5, 0)
  t.check("setTextureFrame", is(pixel(c, 80, 50), RED))
  g3.setTextureFrame(white, white)
  r:removeObject(id)

  g3.setFilter("nearest")
  draw(1.5, 2.5, 0.5, 0, -0.7)
  local before = pixel(c, 80, 60)
  g3.setTextureOffset(floor, 8, 0)
  draw(1.5, 2.5, 0.5, 0, -0.7)
  t.check("setTextureOffset", not is(before, pixel(c, 80, 60)) and either(pixel(c, 80, 60), RED, DARKRED))
  g3.setTextureOffset(floor, 0, 0)

  r:setFog(1)
  draw(1.5, 2.5, 0.5, 0)
  local p = pixel(c, 80, 50)
  t.check("setFog", p[1] < 100 and p[2] < 100)
  r:setFog(100)
  g3.setShade(0, 0, 255)
  draw(1.5, 2.5, 0.5, 0)
  t.check("setShade", is(pixel(c, 80, 50), BLUE))
  g3.setGlow(255, 255, 0)
  draw(1.5, 2.5, 0.5, 0)
  t.check("setGlow", is(pixel(c, 80, 50), YELLOW))
  g3.setShade(0, 0, 0)
  g3.setFilter("dither")

  -- The wall gets another picture
  local green = g.newCanvas(64, 64)
  green:mapPixel(function() return unpack(GREEN) end)
  local other = checker(WHITE, YELLOW)
  w = newRoom(floor, ceil, other, 5)
  draw(2.5, 2.5, 0.5, 0)
  local replaced = not is(pixel(c, 80, 50), GREEN) and g3.newTexture(green, other) == other
  draw(2.5, 2.5, 0.5, 0)
  t.check("replaced texture", replaced and is(pixel(c, 80, 50), GREEN) and t.errors(g3.newTexture, green, 1023)
          and t.errors(g3.newTexture, g.newCanvas(32, 64), other))
  w = old

  w:setSeen(4, 4, false)
  t.check("seen", not w:isSeen(4, 4) and w:isSeen(5, 4))
  t.check("errors", t.errors(w.setCell, w, 9, 0, "open") and t.errors(w.setTextures, w, 1, 1, 999, 1, 1)
          and t.errors(g3.newWorld, 0, 5) and t.errors(g3.newWorld, 65, 5)
          and t.errors(g3.newTexture, g.newCanvas(300, 10)))
  t.check("release", w:release())
  t.finish()
end
