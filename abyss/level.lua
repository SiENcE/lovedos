--
-- The map: rooms, light and objects
--

local assets = require("assets")
local g3 = love.graphics3d

local WIDTH, HEIGHT = 34, 24
local level = { torches = {}, items = {}, goblins = {}, lava = {} }

local world, tex


local function room(x0, y0, x1, y1, floor, ceil, ft, ct, wt, st)
  for y = y0, y1 do
    for x = x0, x1 do
      world:setCell(x, y, "open", floor, ceil)
      world:setTextures(x, y, ft, ct, wt, st)
    end
  end
end


local function torch(x, y, z, radius, brightness)
  local id = world:newSprite(tex.torch + #level.torches % 2, x, y, z, 0.25, 0.5)
  world:setBright(id, true)
  level.torches[#level.torches + 1] = id
  -- The light is a bit away from the wall
  world:addLight(x, y, z + 0.4, radius or 5, brightness or 0.95)
end


local function decal(kind, x, y, z, side)
  -- Puts something on the wall at this side of the cell
  local angle = { south = 0, west = 0.5, north = 1, east = 1.5 }
  local dx = side == "west" and 0.01 or side == "east" and 0.99 or 0.5
  local dy = side == "north" and 0.01 or side == "south" and 0.99 or 0.5
  return world:newModel(assets.mesh[kind], x + dx, y + dy, z, angle[side] * math.pi)
end


local function item(kind, x, y, z, size)
  local id = world:newSprite(tex[kind], x, y, z or world:getFloor(x, y), size or 0.3, size or 0.3)
  level.items[id] = kind
  return id
end


local function cavern()
  -- An uneven floor and ceiling: the heights belong to the grid points, so
  -- that neighbouring cells fit together
  local rows = {
    "####.......####", "##...........##", "#...#.........#",
           "..............#", "#.........#....", "#.............#",
           "##............#", "##..#........##", "###......#..###",
           "#####...#######",
  }
  local function open(x, y)
    local row = rows[y - 11]
    return row and row:sub(x - 7, x - 7) == "." or false
  end
  local function dist(x, y) return math.sqrt((x - 15) ^ 2 + ((y - 16) * 1.2) ^ 2) end
  local function floor(x, y)
    return -0.5 - 1.1 * math.max(0, 1 - dist(x, y) / 4.6)
           + (love.math.noise(x * 0.7, y * 0.7) - 0.5) * 0.24
  end
  local function ceil(x, y)
    return 0.75 + 1.3 * math.max(0, 1 - dist(x, y) / 8)
           + (love.math.noise(x * 0.6 + 9, y * 0.6) - 0.5) * 0.7
  end
  local passages = { [15 * 64 + 8] = true, [12 * 64 + 15] = true,
                     [12 * 64 + 16] = true, [16 * 64 + 22] = true }
  for y = 12, 21 do
    for x = 8, 22 do
      if open(x, y) then
        -- Cut the corners
        local n, e, s, w = open(x, y - 1), open(x + 1, y), open(x, y + 1), open(x - 1, y)
        local kind = "open"
        if not passages[y * 64 + x] then
          if n and e and not s and not w then kind = "sw"
          elseif n and w and not s and not e then kind = "se"
          elseif s and e and not n and not w then kind = "nw"
          elseif s and w and not n and not e then kind = "ne" end
        end
        world:setCell(x, y, kind)
        world:setTextures(x, y, tex.moss, tex.darkrock, tex.rock)
        world:setFloor(x, y, floor(x, y), floor(x + 1, y), floor(x + 1, y + 1), floor(x, y + 1))
        world:setCeiling(x, y, ceil(x, y), ceil(x + 1, y), ceil(x + 1, y + 1), ceil(x, y + 1))
        if dist(x + 0.5, y + 0.5) < 4.6 then
          world:setWater(x, y, -0.72, tex.water)
        end
      end
    end
  end
end


function level.load()
  tex = assets.tex
  local mesh = assets.mesh
  world = g3.newWorld(WIDTH, HEIGHT)
  level.world = world

  -- The cell in which it starts, with cut corners
  room(2, 3, 6, 7, 0, 1.25, tex.flags, tex.beams, tex.brick)
  for _, c in ipairs { { 2, 3, "nw" }, { 6, 3, "ne" }, { 6, 7, "se" }, { 2, 7, "sw" } } do
    world:setCell(c[1], c[2], c[3])
  end
  level.inscription1 = decal("inscription", 4, 3, 0.1, "north")
  decal("banner", 2, 5, 0.12, "west")
  torch(3.5, 3.12, 0.45)
  torch(5.5, 3.12, 0.45)
  torch(4.5, 7.88, 0.45)
  world:setSolid(world:newModel(mesh.crate, 3.3, 7.3, 0, 0.2), 0.5, 0.5, 0.5)
  item("potion", 3.3, 7.3, 0.5)
  item("skull", 5.6, 6.8)

  -- Corridor behind a door
  room(7, 5, 10, 5, 0, 1, tex.flags, tex.beams, tex.mossy)
  level.door1 = world:setDoor(6, 5, "east", tex.door)
  torch(9.5, 5.1, 0.35, 3.5, 0.7)

  -- The great hall. A ramp leads up to a balcony
  room(11, 2, 20, 9, 0, 3, tex.tiles, tex.beams, tex.brick, tex.sandstone)
  for x = 14, 16 do
    local a, b = (x - 14) * 0.45, (x - 13) * 0.45
    for y = 2, 3 do world:setFloor(x, y, a, b, b, a) end
  end
  for x = 17, 20 do
    for y = 2, 3 do world:setFloor(x, y, 1.35) end
  end
  for y = 4, 5 do world:setFloor(20, y, 1.35) end
  for _, x in ipairs { 12, 17, 19 } do decal("banner", x, 2, 1.7, "north") end
  for _, y in ipairs { 3, 7 } do decal("banner", 11, y, 1.3, "west") end
  decal("banner", 20, 6, 1.3, "east")
  for _, p in ipairs { { 13.5, 5 }, { 13.5, 8 }, { 18, 5 }, { 18, 8 } } do
    world:setSolid(world:newModel(mesh.column, p[1], p[2], 0), 0.5, 0.5, 3)
  end
  torch(11.12, 6.5, 0.8, 6)
  torch(14.5, 2.12, 1.5, 6)
  torch(20.88, 7.5, 0.8, 6)
  torch(18.5, 2.12, 1.9, 5)
  torch(13.5, 9.88, 0.7, 5)
  torch(18.5, 9.88, 0.7, 5)
  item("key", 20.4, 4.6)
  item("potion", 19.5, 8.8)
  item("skull", 12.2, 8.9)

  -- Down to the cavern
  room(15, 10, 16, 11, 0, 1.2, tex.flags, tex.darkrock, tex.sandstone)
  for x = 15, 16 do
    world:setFloor(x, 11, 0, 0, -0.55, -0.55)
    world:setCeiling(x, 11, 1.2, 1.2, 0.9, 0.9)
  end
  cavern()
  for x = 11, 18 do
    world:setSolid(world:newModel(mesh.plank, x + 0.5, 15.5, -0.42), 1, 0.8, 0.08)
  end
  for _, x in ipairs { 11.1, 13.7, 16.3, 18.9 } do
    world:newModel(mesh.post, x, 15.05, -0.42)
    world:newModel(mesh.post, x, 15.95, -0.42)
  end
  for _, p in ipairs { { 10.5, 13.5 }, { 20.6, 18.3 }, { 13.5, 20.7 }, { 19.4, 13.5 },
                       { 10.4, 18.3 }, { 21.3, 15.3 } } do
    local id = item("mushroom", p[1], p[2], nil, 0.45)
    level.items[id] = "mushroom"
    world:addLight(p[1], p[2], world:getFloor(p[1], p[2]) + 0.4, 4, 0.6)
  end
  item("skull", 14.5, 20.5)
  world:addLight(15, 16.5, 1.3, 8, 0.6)

  -- The lever
  room(6, 15, 7, 15, -0.5, 0.4, tex.moss, tex.darkrock, tex.mossy)
  room(3, 13, 5, 17, -0.5, 0.7, tex.flags, tex.beams, tex.mossy)
  level.lever = decal("lever", 3, 15, -0.3, "west")
  level.leverOn = decal("leverOn", 3, 15, -0.3, "west")
  world:setVisible(level.leverOn, false)
  torch(3.12, 14.3, 0, 4)
  item("potion", 4.6, 17.5)
  world:setSolid(world:newModel(mesh.crate, 5.4, 13.6, -0.5, -0.3), 0.5, 0.5, 0.5)

  -- The shrine, behind a locked door and a portcullis
  room(23, 16, 24, 16, -0.4, 0.6, tex.flags, tex.beams, tex.slabs)
  level.door2 = world:setDoor(22, 16, "east", tex.door)
  level.gate = world:setDoor(24, 16, "east", tex.portcullis, true)
  torch(23.5, 16.1, -0.1, 3, 0.7)
  room(25, 12, 31, 20, -0.3, 2.2, tex.slabs, tex.beams, tex.purple)
  for _, c in ipairs { { 25, 12, "nw" }, { 31, 12, "ne" }, { 31, 20, "se" }, { 25, 20, "sw" } } do
    world:setCell(c[1], c[2], c[3])
  end
  for y = 13, 19 do
    for x = 26, 30 do
      local path = y == 16 and x < 28
      local island = x >= 28 and x <= 29 and y >= 15 and y <= 17
      if not path and not island then
        world:setFloor(x, y, -0.75)
        world:setTextures(x, y, tex.lava, tex.beams, tex.purple, tex.slabs)
        level.lava[y * WIDTH + x] = true
        if (x + y) % 2 == 0 then world:addLight(x + 0.5, y + 0.5, -0.45, 4, 0.3) end
      end
    end
  end
  level.inscription2 = decal("inscription", 31, 16, 0.4, "east")
  decal("banner", 31, 14, 0.6, "east")
  decal("banner", 31, 18, 0.6, "east")
  decal("banner", 28, 12, 0.6, "north")
  decal("banner", 28, 20, 0.6, "south")
  world:setSolid(world:newModel(mesh.pedestal, 29, 16.5, -0.3), 0.5, 0.5, 0.55)
  level.gem = world:newModel(mesh.gem, 29, 16.5, 0.55)
  world:setBright(level.gem, true)
  world:addLight(29, 16.5, 0.6, 3.5, 0.7)
  for _, p in ipairs { { 27.5, 12.12 }, { 30.5, 12.12 }, { 27.5, 20.88 }, { 30.5, 20.88 },
                       { 31.88, 15.2 }, { 31.88, 17.8 } } do
    torch(p[1], p[2], 0.6, 6, 0.8)
  end

  world:setFog(0.022)
  world:bakeLights(0.17)

  -- Goblins walk between these places
  for _, path in ipairs {
    { { 12.2, 6.5 }, { 19, 6.5 }, { 19, 9.2 }, { 12.3, 9.2 } },
    { { 12.5, 13.5 }, { 19.5, 13.6 }, { 20.6, 17 }, { 19.3, 13.6 } },
  } do
    local x, y = path[1][1], path[1][2]
    local id = world:newSprite(tex.goblin, x, y, world:getFloor(x, y), 0.8, 0.8, 8)
    level.goblins[#level.goblins + 1] = {
      id = id, x = x, y = y, z = world:getFloor(x, y), angle = 0, path = path,
      goal = 2, health = 3, step = 0, wait = 0,
    }
  end
end


function level.isLava(x, y)
  return level.lava[math.floor(y) * WIDTH + math.floor(x)]
end


return level
