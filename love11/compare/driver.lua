--
-- Becomes the main.lua of a copy of demo or abyss (whose own one is renamed to
-- game.lua) and plays a scene of it with a fixed time and random numbers. The
-- pictures are saved, and have to be the same in LoveDOS and with love11.
--
--   love <copy> <scene>
--

local shots, now = 0, 0
local keys = {}

-- The same numbers everywhere
local seed = 1234
function math.random(a, b)
  seed = seed * 16807 % 2147483647
  local r = (seed - 1) / 2147483646
  if not a then return r end
  if not b then a, b = 1, a end
  return a + math.floor(r * (b - a + 1))
end
love.math.setRandomSeed(42)
love.timer.getTime = function() return now end
love.timer.getFPS = function() return 60 end
love.keyboard.isDown = function(...)
  for _, key in ipairs { ... } do if keys[key] then return true end end
  return false
end
love.mouse.setRelativeMode = function() end
love.mouse.getPosition = function() return 160, 100 end

-- What depends on the computer
love.system.getMemUsage = function() return 1234 end
love.system.getOS = function() return "OS" end
love.window.getVSync = function() return 1 end
love.filesystem.getSource = function() return "game" end
love.filesystem.getSaveDirectory = function() return "save" end
love.filesystem.getDirectoryItems = function() return { "main.lua" } end
if love.joystick then love.joystick.getJoysticks = function() return {} end end

require("game")


local function frame(dt, shot)
  now = now + dt
  love.update(dt)
  if not shot then return end
  shots = shots + 1
  love.graphics.origin()
  love.graphics.clear()
  love.draw()
  love.graphics.captureScreenshot(("s%03d.png"):format(shots))
  love.graphics.present()
end

local function press(key) love.keypressed(key, key, false) end


local scenes = {}

function scenes.demo()
  for page = 1, 7 do
    if page == 5 then
      keys.a = true
      for c in ("Hello 1 2 3"):gmatch(".") do love.textinput(c) end
      love.wheelmoved(0, 2)
    end
    for _ = 1, 4 do frame(0.37, true) end
    if page == 7 then
      press("c")
      love.handlers.demo("Received a custom event")
      frame(0.1, true)
    end
    press("right")
  end
end

local function tour(first, last)
  -- 60 seconds, of which each call only draws a part
  return function()
    for i = 1, 600 do
      if i > last * 10 then break end
      frame(0.1, i % 10 == 5 and i > first * 10)
    end
  end
end
scenes.tour1, scenes.tour2, scenes.tour3 = tour(0, 20), tour(20, 40), tour(40, 60)

function scenes.walk()
  local function hold(key, steps)
    keys[key] = true
    for i = 1, steps do frame(0.05, i % 5 == 0) end
    keys[key] = nil
  end
  hold("up", 10)
  press("e")
  hold("pageup", 10)
  hold("right", 10)
  press("space")
  hold("up", 25)
  hold("left", 25)
  hold("pagedown", 15)
  press("home")
  hold("up", 40)
  press("tab")
  frame(0.05, true)
  press("tab")
  for _, key in ipairs { "f", "1", "2", "t", "1", "3" } do
    press(key)
    frame(0.05, true)
    hold("d", 5)
  end
  hold("left", 20)
  hold("w", 40)
end


function love.errorhandler(message)
  print("Error: " .. tostring(message))
  return function() return 1 end
end


function love.run()
  local arguments = love.argv or arg      -- In LoveDOS and LÖVE
  return function()
    local name
    for _, a in pairs(arguments) do if scenes[a] then name = a end end
    love.load(name:find("tour") and { "game", "--tour" } or { "game" })
    scenes[name]()
    love.filesystem.write("done.txt", tostring(shots))
    return 0
  end
end
