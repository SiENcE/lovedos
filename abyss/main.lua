--
-- The Drowned Vault: a demo of love.graphics3d in the style of Ultima
-- Underworld. Run it with `love abyss`.
--
--   love abyss --tour     flies through the level instead
--   love abyss --bench    measures the speed along the tour, writes
--                         save/abyss/abyss.txt and exits
--

local assets = require("assets")
local level = require("level")
local g, g3 = love.graphics, love.graphics3d
local floor, sin, cos, pi = math.floor, math.sin, math.cos, math.pi

local RADIUS, HEIGHT, EYE, STEP = 0.22, 0.7, 0.55, 0.32
local PANEL_Y = 160
local FOV = 1.25
local REACH = 1.6
local MESSAGE_WIDTH = 194

local world
local time = 0
local player = {
  x = 3.5, y = 5.5, z = 0, vz = 0, yaw = 0, pitch = 0, bob = 0,
  health = 100, onGround = true, items = {},
}
local spawn = { player.x, player.y, 0 }
local options = { full = false, detail = "auto", filter = true, torch = true, fps = false,
                  invert = false }
local tour, bench
local messages, lastMessage = {}, nil
local moving = {}      -- Doors which are opening or closing
local mapCanvas, showMap
local flash = 0


local function say(text)
  -- Shows a message on the parchment
  if text == lastMessage then return end
  lastMessage = text
  local font, line = g.getFont(), nil
  for word in text:gmatch("%S+") do
    local longer = line and line .. " " .. word or word
    if line and font:getWidth(longer) > MESSAGE_WIDTH then
      messages[#messages + 1] = line
      longer = word
    end
    line = longer
  end
  messages[#messages + 1] = line
  while #messages > 3 do table.remove(messages, 1) end
end


---------------------------------------------------------------------- Player

local function moveDoor(door, target)
  moving[door] = target
end


local function hurt(amount)
  if player.health <= 0 then return end
  player.health = player.health - amount
  flash = 0.25
  if player.health <= 0 then
    say("You are dragged back to your cell...")
    player.x, player.y, player.z = spawn[1], spawn[2], spawn[3]
    player.vz, player.yaw, player.pitch = 0, 0, 0
    player.health = 100
  end
end


local function takeItem(id, kind)
  if kind == "potion" then
    player.health = math.min(player.health + 40, 100)
    say("You drink the red potion. You feel better.")
  elseif kind == "key" then
    player.items.key = true
    say("You take the golden key.")
  elseif kind == "mushroom" then
    say("The mushroom glows faintly. Best not to eat it.")
    return
  elseif kind == "skull" then
    say("An earlier visitor.")
    return
  end
  assets.play("take")
  world:removeObject(id)
  level.items[id] = nil
end


local function useDoor(door)
  local closed = (moving[door] or world:getDoorOpen(door)) == 0
  if door == level.gate then
    if closed then say("The portcullis is far too heavy to lift.") end
    return
  end
  if door == level.door2 and not player.items.key then
    say("The door is locked.")
    assets.play("click")
    return
  end
  moveDoor(door, closed and 1 or 0)
  assets.play("door")
end


local function find(sx, sy, width, height)
  -- What is at this position of the view. Picking is exact to the pixel, which
  -- makes small things hard to hit: look around the position, too
  local kind, dist, _, _, _, id = world:pick(sx, sy, width, height, 12)
  if kind == "object" or kind == "door" then return kind, dist, id end
  for _, radius in ipairs { 5, 10 } do
    for i = 0, 7 do
      local x, y = sx + cos(i * pi / 4) * radius, sy + sin(i * pi / 4) * radius
      local kind2, dist2, _, _, _, id2 = world:pick(x, y, width, height, REACH)
      if kind2 == "object" and dist2 <= REACH then return kind2, dist2, id2 end
    end
  end
  return kind, dist, id
end


local function use(sx, sy, width, height)
  -- Uses or hits what is at this position of the view
  local kind, dist, id = find(sx, sy, width, height)
  for _, m in ipairs(level.goblins) do
    if m.id == id and kind == "object" then
      assets.play("swing")
      if dist > REACH then return end
      assets.play("hit")
      m.health = m.health - 1
      m.push = 0.15
      m.angry = true
      if m.health <= 0 then
        say("The goblin falls.")
        world:removeObject(m.id)
        m.dead = true
        local skull = world:newSprite(assets.tex.skull, m.x, m.y, m.z, 0.3, 0.3)
        level.items[skull] = "skull"
        level.cleanup = true
      end
      return
    end
  end
  if not kind or dist > REACH then return end
  if kind == "object" then
    if id == level.lever or id == level.leverOn then
      level.pulled = not level.pulled
      world:setVisible(level.lever, not level.pulled)
      world:setVisible(level.leverOn, level.pulled)
      assets.play("click")
      moveDoor(level.gate, level.pulled and 1 or 0)
      say(level.pulled and "Somewhere in the east iron grinds on stone."
                        or "Something heavy falls shut.")
    elseif id == level.inscription1 then
      say("\"The Eye lies where fire never sleeps.\"")
    elseif id == level.inscription2 then
      say("\"Who takes the Eye shall see in darkness.\"")
    elseif id == level.gem then
      world:removeObject(id)
      level.gem = nil
      player.items.gem = true
      assets.play("take")
      say("You hold the Eye of the Abyss!")
      say("Its light will guide you through the dark.")
    elseif level.items[id] then
      takeItem(id, level.items[id])
    end
  elseif kind == "door" then
    useDoor(id)
  end
end


local function updatePlayer(dt)
  local p = player
  local down = love.keyboard.isDown
  if down("left") then p.yaw = p.yaw - 2.2 * dt end
  if down("right") then p.yaw = p.yaw + 2.2 * dt end
  if down("pageup") then p.pitch = p.pitch + 1.5 * dt end
  if down("pagedown") then p.pitch = p.pitch - 1.5 * dt end
  p.pitch = math.max(-1.2, math.min(1.2, p.pitch))

  local forward = (down("w", "up") and 1 or 0) - (down("s", "down") and 1 or 0)
  local side = (down("d") and 1 or 0) - (down("a") and 1 or 0)
  local water = world:getWater(p.x, p.y)
  local swimming = water and p.z < water - 0.35
  local speed = (down("lshift") and 1.2 or 2.4) * (swimming and 0.6 or 1)
  if forward ~= 0 and side ~= 0 then speed = speed * 0.71 end
  local dx = (cos(p.yaw) * forward - sin(p.yaw) * side) * speed * dt
  local dy = (sin(p.yaw) * forward + cos(p.yaw) * side) * speed * dt

  -- Climbing out of the water is easier
  local fz, cz
  p.x, p.y, fz, cz = world:move(p.x, p.y, p.z, dx, dy, RADIUS, HEIGHT,
                                swimming and 0.7 or STEP)
  if swimming then
    -- Float to the surface
    if not p.swimming then
      assets.play("splash")
      say("You swim in the cold water.")
    end
    p.vz = p.vz * (1 - math.min(dt * 5, 1)) + (water - 0.42 - p.z) * 6 * dt
    p.z = math.max(p.z + p.vz * dt, fz)
    p.onGround = false
  elseif p.z > fz + 0.01 and not (p.onGround and p.z - fz < STEP) then
    p.vz = p.vz - 7 * dt
    p.z = p.z + p.vz * dt
    p.onGround = false
    if p.z + HEIGHT > cz then p.z, p.vz = cz - HEIGHT, math.min(p.vz, 0) end
    if p.z <= fz then
      if p.vz < -5 then hurt(floor((-p.vz - 5) * 12)) end
      p.z, p.vz, p.onGround = fz, 0, true
      assets.play("step1")
    end
  else
    -- Follow the ground smoothly on steps
    p.z = p.z + (fz - p.z) * math.min(dt * 12, 1)
    if math.abs(p.z - fz) < 0.005 then p.z = fz end
    p.vz, p.onGround = 0, true
  end
  p.swimming = swimming

  if forward ~= 0 or side ~= 0 then
    local old = p.bob
    p.bob = p.bob + speed * dt * 3.2
    if p.onGround and floor(old / pi) ~= floor(p.bob / pi) then
      assets.play(floor(p.bob / pi) % 2 == 0 and "step1" or "step2")
    end
  end

  if p.onGround and level.isLava(p.x, p.y) and p.z < -0.6 then
    p.burn = (p.burn or 0) - dt
    if p.burn <= 0 then
      p.burn = 0.4
      say("The lava burns you!")
      hurt(15)
    end
  end
end


---------------------------------------------------------------------- World

local function updateGoblin(m, dt)
  local dx, dy = player.x - m.x, player.y - m.y
  local dist = math.sqrt(dx * dx + dy * dy)
  local goal = m.path[m.goal]
  -- Looking for the player takes a ray: not in every frame
  m.look = (m.look or 0) - dt
  if m.look <= 0 then
    m.look = 0.3
    local sees = not tour and dist < 6 and math.abs(player.z - m.z) < 1 and
      not world:raycast(m.x, m.y, m.z + 0.6, dx, dy, player.z - m.z, dist)
    if sees and not m.angry then assets.play("growl", m.x, m.y) end
    m.angry = sees
  end
  local speed = 0.9
  if m.angry then
    speed = 1.5
  else
    dx, dy = goal[1] - m.x, goal[2] - m.y
    dist = math.sqrt(dx * dx + dy * dy)
    if dist < 0.3 then m.goal = m.goal % #m.path + 1 end
  end
  if dist > 0.01 then
    -- Turn towards the goal
    local d = (math.atan2(dy, dx) - m.angle + pi) % (2 * pi) - pi
    m.angle = m.angle + d * math.min(dt * 6, 1)
  end
  if m.push then
    speed = -4
    m.push = m.push - dt
    if m.push <= 0 then m.push = nil end
  end
  if m.angry and dist < 0.65 and not m.push then
    speed = 0
    m.wait = m.wait - dt
    if m.wait <= 0 then
      m.wait = 1
      assets.play("hit", m.x, m.y)
      say("The goblin hits you.")
      hurt(12)
    end
  end
  local fz, free, _
  local x, y = m.x, m.y
  m.x, m.y, fz, _, free = world:move(x, y, m.z, cos(m.angle) * speed * dt,
                                     sin(m.angle) * speed * dt, 0.25, 0.7, 0.35, m.id)
  local water = world:getWater(m.x, m.y)
  if water and fz < water - 0.2 then
    -- Goblins can't swim
    m.x, m.y, free = x, y, false
  end
  if not free and not m.angry then
    m.stuck = (m.stuck or 0) + dt
    if m.stuck > 1 then m.goal, m.stuck = m.goal % #m.path + 1, 0 end
  end
  m.z = m.z + (world:getFloor(m.x, m.y) - m.z) * math.min(dt * 10, 1)
  m.step = m.step + math.abs(speed) * dt * 5
  world:setPosition(m.id, m.x, m.y, m.z)
  world:setAngle(m.id, m.angle)
  world:setTexture(m.id, assets.tex.goblin + floor(m.step) % 4 * 8)
end


local frames = {}
local function animate(name, count, speed)
  local tex = assets.tex[name]
  local frame = floor(time * speed) % count
  if frames[name] ~= frame then
    frames[name] = frame
    g3.setTextureFrame(tex, tex + frame)
    if name == "torch" then g3.setTextureFrame(tex + 1, tex + (frame + 2) % count) end
  end
end


local drip = 2
local function updateWorld(dt)
  animate("torch", 4, 9)
  animate("water", 4, 5)
  animate("lava", 4, 3)
  g3.setTextureOffset(assets.tex.water, time * 5, time * 3)
  g3.setTextureOffset(assets.tex.lava, time * 2, sin(time * 0.5) * 8)

  for door, target in pairs(moving) do
    local open = world:getDoorOpen(door)
    if open < target then open = math.min(open + dt * 0.9, target)
    else open = math.max(open - dt * 1.4, target) end
    world:setDoorOpen(door, open)
    if open == target then moving[door] = nil end
  end

  for i = #level.goblins, 1, -1 do
    local m = level.goblins[i]
    if m.dead then table.remove(level.goblins, i) else updateGoblin(m, dt) end
  end

  if level.gem then
    world:setAngle(level.gem, time * 1.5)
    world:setPosition(level.gem, 29, 16.5, 0.6 + 0.05 * sin(time * 2))
    world:setDynamicLight(2, 29, 16.5, 0.6, 3, 0.35 + 0.2 * sin(time * 2))
  else
    world:setDynamicLight(2)
  end

  -- The player's torch flickers, the Eye doesn't
  if player.items.gem then
    world:setTorch(0.9)
  elseif options.torch then
    world:setTorch(0.5 + 0.05 * sin(time * 9) + 0.04 * sin(time * 23))
  else
    world:setTorch(0)
  end

  drip = drip - dt
  if drip < 0 then
    drip = 1 + math.random() * 4
    assets.play("drip", 12 + math.random() * 7, 13 + math.random() * 6)
  end
end


---------------------------------------------------------------------- Tour

-- Position, direction, pitch and duration of the way there
local route = {
  { 3, 6.8, 0.6, -0.55, 0, 0 }, { 5, 5.5, 0.55, 0, 0, 3 }, { 8, 5.5, 0.55, 0, 0, 2 },
  { 11.5, 5.5, 0.55, 0.1, 0.15, 2 }, { 15.5, 6.5, 0.6, -0.7, 0.35, 2.5 },
  { 15.5, 6.5, 0.6, -3.3, 0.2, 3 }, { 12.5, 4, 0.6, -5.8, 0.1, 2 },
  { 14, 3, 0.6, -6.28, 0.1, 1 }, { 18, 3, 1.95, -6, -0.2, 2 },
  { 19.5, 3.2, 1.95, -3.7, -0.35, 2 }, { 17.2, 4.5, 1.6, -4.1, -0.3, 2 },
  { 15.8, 9, 0.6, -4.7, -0.1, 2 }, { 16, 11.8, 0.1, -4.6, -0.2, 2 },
  { 15, 13.2, 0.1, -4.2, -0.3, 2 }, { 12, 14, 0.15, -5.5, -0.35, 2.5 },
  { 10.8, 15.5, 0.2, -6.28, -0.15, 2 }, { 15, 15.5, 0.25, -5.7, -0.5, 2.5 },
  { 18.8, 15.5, 0.2, -6.1, 0, 2 }, { 21.5, 16.5, 0.1, -6.28, 0, 2 },
  { 24, 16.5, 0.15, -6.28, 0, 2 }, { 25.6, 16.5, 0.4, -6.1, 0.1, 2 },
  { 26, 13, 0.7, -5.3, -0.3, 3 }, { 29.5, 13, 1, -4.4, -0.45, 3 },
  { 30.5, 17.5, 0.9, -2.6, -0.4, 3 }, { 28, 16.5, 0.35, 0, 0, 3 },
}

local function tourPosition(t)
  local i = 2
  while route[i] and t > route[i][6] do
    t = t - route[i][6]
    i = i + 1
  end
  if not route[i] then return end
  local a, b = route[i - 1], route[i]
  local f = t / b[6]
  f = f * f * (3 - 2 * f)
  local res = {}
  for k = 1, 5 do res[k] = a[k] + (b[k] - a[k]) * f end
  return res
end

local function updateTour(dt)
  tour = tour + dt
  local p = tourPosition(tour)
  if not p then tour = 0 return end
  player.x, player.y, player.z, player.yaw, player.pitch =
    p[1], p[2], p[3] - EYE, p[4], p[5]
  -- Doors open on the way
  if player.x > 5 and player.x < 9 then moveDoor(level.door1, 1) end
  if player.x > 20 and player.y > 12 then
    moveDoor(level.door2, 1)
    moveDoor(level.gate, 1)
  end
end


---------------------------------------------------------------------- Drawing

local function viewSize()
  if options.full then return 320, 200 end
  return 320, PANEL_Y
end


-- With "auto" detail a slow computer draws only every second pixel and row
-- while the view moves, and all of them as soon as it stands still
local AUTO_LIMIT = 0.11       -- Seconds for a picture in high detail
local AUTO_STILL = 0.4        -- Seconds without movement
local auto = { time = 0, still = 0 }

local function selectDetail()
  local p = player
  local now = love.timer.getTime()
  if p.x ~= auto.x or p.y ~= auto.y or p.z ~= auto.z or p.yaw ~= auto.yaw or
     p.pitch ~= auto.pitch then
    auto.x, auto.y, auto.z, auto.yaw, auto.pitch = p.x, p.y, p.z, p.yaw, p.pitch
    auto.still = now
  end
  local low = options.detail == "low"
  if options.detail == "auto" then
    low = auto.time > AUTO_LIMIT and now - auto.still < AUTO_STILL
  end
  g3.setDetail(low and "low" or "high")
  return low
end


local function drawView(width, height)
  if not width then width, height = viewSize() end
  local p = player
  local bob = p.onGround and not tour and sin(p.bob) * 0.022 or 0
  world:setCamera(p.x, p.y, p.z + EYE + bob, p.yaw, p.pitch, FOV)
  world:draw(0, 0, width, height)
end


local function drawPanel()
  local c = assets.palette
  g.setColor(1, 1, 1)
  g.draw(assets.panel, 0, PANEL_Y)
  -- Health, and how well the player can be seen
  local h = floor(player.health * 0.29)
  g.setColor(c.red)
  g.rectangle("fill", 7, PANEL_Y + 36 - h, 10, h)
  g.setColor(c.pink)
  g.rectangle("fill", 8, PANEL_Y + 36 - h, 2, h)
  local light = world:getLight(player.x, player.y, player.z + 0.5)
  h = floor(math.min(light, 1.2) / 1.2 * 29)
  g.setColor(c.gold)
  g.rectangle("fill", 24, PANEL_Y + 36 - h, 10, h)
  g.setColor(1, 1, 1)
  if player.items.key then g.draw(assets.key, 39, PANEL_Y + 5, 0, 0.5) end
  if player.items.gem then g.draw(assets.gem, 39, PANEL_Y + 20, 0, 0.5) end

  g.setColor(c.ink)
  for i, text in ipairs(messages) do g.print(text, 64, PANEL_Y - 1 + i * 9) end

  -- Compass: north is up in the map
  local x, y, a = 289.5, PANEL_Y + 20.5, player.yaw
  g.setColor(c.red)
  local nx, ny = cos(-pi / 2 - a - pi / 2), sin(-pi / 2 - a - pi / 2)
  g.polygon("fill", x + nx * 12, y + ny * 12, x - ny * 3.5, y + nx * 3.5, x + ny * 3.5, y - nx * 3.5)
  g.setColor(c.white)
  g.polygon("fill", x - nx * 12, y - ny * 12, x + ny * 3.5, y - nx * 3.5, x - ny * 3.5, y + nx * 3.5)
end


local function drawMap()
  -- The parts seen so far; drawn once when it is opened
  local c = assets.palette
  local size = 7
  local width, height = world:getDimensions()
  mapCanvas = mapCanvas or g.newCanvas(width * size + 8, height * size + 4)
  mapCanvas:renderTo(function()
    g.clear(c.parchment)
    for y = 0, height - 1 do
      for x = 0, width - 1 do
        local kind = world:getCell(x, y)
        if kind ~= "solid" and world:isSeen(x, y) then
          local px, py = 4 + x * size, 2 + y * size
          g.setColor(level.isLava(x, y) and c.red or world:getWater(x, y) and c.blue or c.sand)
          g.rectangle("fill", px, py, size, size)
          g.setColor(c.ink)
          for _, e in ipairs { { 0, -1, 0, 0, size, 0 }, { 1, 0, size, 0, size, size },
                               { 0, 1, 0, size, size, size }, { -1, 0, 0, 0, 0, size } } do
            if world:getCell(x + e[1], y + e[2]) == "solid" then
              g.line(px + e[3], py + e[4], px + e[5], py + e[6])
            end
          end
          if kind == "nw" or kind == "se" then g.line(px, py + size, px + size, py)
          elseif kind ~= "open" then g.line(px, py, px + size, py + size) end
        end
      end
    end
  end)
  showMap = true
end


local overlay = {}      -- The text is only made again if it changes

function love.draw()
  local low = selectDetail()
  local start = love.timer.getTime()
  drawView()
  -- Low detail takes about half as long
  local duration = (love.timer.getTime() - start) * (low and 1.9 or 1)
  auto.time = auto.time + (duration - auto.time) * 0.2
  local width, height = viewSize()
  local c = assets.palette
  if showMap then
    local x, y = floor((width - mapCanvas:getWidth()) / 2), 0
    if not options.full then g.setScissor(0, 0, width, height) end
    -- Keep the player in sight
    local py = 2 + player.y * 7
    y = math.min(0, math.max(height - mapCanvas:getHeight(), floor(height / 2 - py)))
    if options.full then y = floor((height - mapCanvas:getHeight()) / 2) end
    g.setColor(1, 1, 1)
    g.draw(mapCanvas, x, y)
    g.setColor(c.red)
    g.circle("fill", x + 4 + player.x * 7, y + py, 2.5)
    g.line(x + 4 + player.x * 7, y + py,
           x + 4 + player.x * 7 + cos(player.yaw) * 7, y + py + sin(player.yaw) * 7)
    g.setScissor()
  elseif not tour then
    g.setColor(c.white)
    g.points(width / 2, height / 2, width / 2 - 3, height / 2, width / 2 + 3, height / 2,
             width / 2, height / 2 - 3, width / 2, height / 2 + 3)
  end
  if flash > 0 then
    g.setColor(c.red)
    g.setLineWidth(3)
    g.rectangle("line", 1, 1, width - 3, height - 3)
    g.setLineWidth(1)
  end
  if not options.full then drawPanel() end
  if options.fps then
    local fps = love.timer.getFPS()
    if fps ~= overlay.value then
      local cells, polys, spans = world:getStats()
      overlay.value = fps
      overlay.text = string.format("%d fps  %d cells  %d polygons  %d spans", fps, cells, polys, spans)
    end
    g.setColor(c.white)
    g.print(overlay.text, 4, 2)
  end
end


---------------------------------------------------------------------- Bench

local function runBench(loadTime)
  -- Draws pictures along the tour as fast as possible, in several modes
  local out = {}
  local getTime = love.timer.getTime
  local total = 0
  for i = 2, #route do total = total + route[i][6] end
  world:setDoorOpen(level.door1, 1)
  world:setDoorOpen(level.door2, 1)
  world:setDoorOpen(level.gate, 1)
  world:setTorch(0.5)
  for _, mode in ipairs {
    { "320x160", false, false, "dither" }, { "320x200", true, false, "dither" },
    { "172x112", false, false, "dither", 172, 112 },
    { "160x80", false, true, "dither" },
  } do
    options.full = mode[2]
    g3.setDetail(mode[3] and "low" or "high")
    g3.setFilter(mode[4])
    local sum, worst, count = 0, 0, 24
    local cells, polys, spans, pixels = 0, 0, 0, 0
    for i = 0, count - 1 do
      local p = tourPosition((i + 0.5) / count * total)
      player.x, player.y, player.z, player.yaw, player.pitch =
        p[1], p[2], p[3] - EYE, p[4], p[5]
      local t0 = getTime()
      drawView(mode[5], mode[6])
      local dt = getTime() - t0
      sum = sum + dt
      worst = math.max(worst, dt)
      local a, b, c, d = world:getStats()
      cells, polys, spans, pixels = cells + a, polys + b, spans + c, pixels + d
    end
    out[#out + 1] = string.format(
      "%-16s %6.1f ms average, %6.1f ms worst; %d cells, %d polygons, %d spans, %d pixels",
      mode[1], sum / count * 1000, worst * 1000, cells / count, polys / count,
      spans / count, pixels / count)
  end
  out[#out + 1] = string.format("loading %.1f s", loadTime)
  local t0 = getTime()
  for i = 1, 5 do drawPanel() g.present() end
  out[#out + 1] = string.format("panel and present %.1f ms", (getTime() - t0) * 200)
  love.filesystem.write("abyss.txt", table.concat(out, "\r\n") .. "\r\n")
end


---------------------------------------------------------------------- Main

local function loading(text)
  g.clear(0, 0, 0)
  g.setColor(1, 1, 1)
  g.print("The Drowned Vault", 110, 80)
  g.print(text, 110, 100)
  g.present()
end


function love.load(args)
  for _, a in ipairs(args) do
    if a == "--tour" then tour = 0 end
    if a == "--bench" then bench = true end
  end
  local t0 = love.timer.getTime()
  loading("Loading...")
  assets.load()
  local pal = g.newImage("gfx/palette.png")
  local function color(row, shade)
    local r, gg, b = pal:getPixel(shade, row)
    return { r, gg, b }
  end
  assets.palette = {
    white = color(0, 15), ink = color(1, 2), parchment = color(2, 11), sand = color(2, 14),
    red = color(5, 8), pink = color(5, 12), blue = color(4, 9), gold = color(8, 10),
  }
  loading("Lighting the torches...")
  level.load()
  world = level.world
  if bench then
    runBench(love.timer.getTime() - t0)
    love.event.quit()
    return
  end
  options.fps = tour ~= nil
  say(string.format("Welcome to the abyss. (%.1f s)", love.timer.getTime() - t0))
  say("WASD and mouse: move, click: use, hit")
  say("Space: jump, Tab: map, 1: detail")
  if love.mouse then love.mouse.setRelativeMode(true) end
  if love.audio then love.audio.setDistanceModel("inverseclamped") end
  love.timer.step()
end


function love.update(dt)
  dt = math.min(dt, 0.1)
  time = time + dt
  flash = math.max(flash - dt, 0)
  if tour then updateTour(dt) else updatePlayer(dt) end
  updateWorld(dt)
  if love.audio then
    love.audio.setPosition(player.x, player.y, 0)
    love.audio.setOrientation(cos(player.yaw), sin(player.yaw), 0, 0, 0, -1)
  end
end


function love.mousemoved(x, y, dx, dy)
  if tour then return end
  player.yaw = player.yaw + dx * 0.006
  if options.invert then dy = -dy end
  player.pitch = math.max(-1.2, math.min(1.2, player.pitch - dy * 0.006))
end


function love.mousepressed(x, y, button)
  if tour then return end
  local width, height = viewSize()
  use(width / 2, height / 2, width, height)
end


function love.keypressed(key)
  if key == "escape" then
    if showMap then showMap = false else love.event.quit() end
  elseif key == "space" then
    if player.onGround and not tour then
      player.vz, player.onGround = 2.7, false
      player.z = player.z + 0.02
    elseif player.swimming then
      player.vz = 1.2
    end
  elseif key == "e" or key == "return" then
    love.mousepressed(0, 0, 1)
  elseif key == "tab" or key == "m" then
    if showMap then showMap = false else drawMap() end
  elseif key == "f" then
    options.full = not options.full
  elseif key == "t" then
    options.torch = not options.torch
  elseif key == "1" then
    options.detail = options.detail == "auto" and "low" or
                     options.detail == "low" and "high" or "auto"
    say("Detail: " .. options.detail)
  elseif key == "2" then
    options.filter = not options.filter
    g3.setFilter(options.filter and "dither" or "nearest")
  elseif key == "3" then
    options.fps = not options.fps
  elseif key == "i" then
    options.invert = not options.invert
    say(options.invert and "Mouse: up looks down" or "Mouse: up looks up")
  elseif key == "home" then
    player.pitch = 0
  elseif key == "f12" then
    g.captureScreenshot("shot.png")
  end
end
