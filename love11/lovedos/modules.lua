--
-- The other modules. LÖVE's own ones are kept as far as possible; this adds
-- what is different in LoveDOS.
--

local graphics = require("lovedos.graphics")
local floor = math.floor
local modules = {}

-- LÖVE's own functions, before they are replaced
local mouse, keyboard, event, window = {}, {}, {}, {}
for real, copy in pairs { [love.mouse] = mouse, [love.keyboard] = keyboard,
                          [love.event] = event, [love.window] = window } do
  for name, f in pairs(real) do copy[name] = f end
end


------------------------------------------------------------------------- Mouse

local mousex, mousey = 160, 100       -- In pixels of the game
local m = {}

local function fromWindow(x, y)
  local ox, oy, sx, sy = graphics.getView()
  return math.max(0, math.min(319, floor((x - ox) / sx))),
         math.max(0, math.min(199, floor((y - oy) / sy)))
end

function graphics.getMouse() return mousex, mousey end

function m.getPosition() return mousex, mousey end
function m.getX() return mousex end
function m.getY() return mousey end
m.isDown = mouse.isDown
function m.setPosition(x, y)
  local ox, oy, sx, sy = graphics.getView()
  mousex, mousey = math.max(0, math.min(319, floor(x))), math.max(0, math.min(199, floor(y)))
  mouse.setPosition(ox + (mousex + 0.5) * sx, oy + (mousey + 0.5) * sy)
end
function m.setX(x) m.setPosition(x, mousey) end
function m.setY(y) m.setPosition(mousex, y) end
function m.setRelativeMode(enable) mouse.setRelativeMode(enable and true or false) end
m.getRelativeMode = mouse.getRelativeMode
function m.isCursorSupported() return true end


---------------------------------------------------------------------- Keyboard

-- LoveDOS uses the same names for the numeric keypad as for the other keys
local keypad = {
  kp7 = "home", kp8 = "up", kp9 = "pageup", kp4 = "left", kp5 = "5", kp6 = "right",
  kp1 = "end", kp2 = "down", kp3 = "pagedown", kp0 = "insert", ["kp."] = "delete",
  ["kp+"] = "+", ["kp-"] = "-", ["kp*"] = "*", ["kp/"] = "/", kpenter = "enter",
}
local keypadKeys = {}
for key, name in pairs(keypad) do keypadKeys[name] = key end

local function isDown(...)
  for i = 1, select("#", ...) do
    local key = select(i, ...)
    -- Names LÖVE doesn't know are an error there
    for _, name in ipairs { key, keypadKeys[key] } do
      local ok, down = pcall(keyboard.isDown, name)
      if ok and down then return true end
    end
  end
  return false
end


------------------------------------------------------------------------ Events

-- Events which only a program in a window gets
local unknownEvents = {}
for _, name in ipairs { "focus", "mousefocus", "visible", "resize", "displayrotated", "textedited",
                        "touchpressed", "touchreleased", "touchmoved", "filedropped",
                        "directorydropped", "lowmemory" } do
  unknownEvents[name] = true
end


local function translate(name, a, b, c, d, ...)
  -- Converts an event to what LoveDOS would report. Returns false to skip it
  if name == "mousemoved" then
    local _, _, sx, sy = graphics.getView()
    if mouse.getRelativeMode() then return name, mousex, mousey, c / sx, d / sy, ... end
    local oldx, oldy = mousex, mousey
    mousex, mousey = fromWindow(a, b)
    if mousex == oldx and mousey == oldy then return false end
    return name, mousex, mousey, mousex - oldx, mousey - oldy, ...
  elseif name == "mousepressed" or name == "mousereleased" then
    if not mouse.getRelativeMode() then mousex, mousey = fromWindow(a, b) end
    return name, mousex, mousey, c, d, ...
  elseif name == "keypressed" or name == "keyreleased" then
    if a == "return" and keyboard.isDown("lalt", "ralt") then
      -- The usual key for switching to the full screen
      if name == "keypressed" and not c then window.setFullscreen(not window.getFullscreen()) end
      return false
    end
    return name, keypad[a] or a, keypad[b] or b, c, d, ...
  elseif unknownEvents[name] then
    return false
  end
  return name, a, b, c, d, ...
end


-- Like in LoveDOS the events are moved to a queue in Lua. LÖVE's own one drops
-- the arguments after a nil
local queue, first, last = {}, 1, 0

local function enqueue(name, ...)
  if name then
    last = last + 1
    queue[last] = { n = select("#", ...) + 1, name, ... }
  end
end

local function pop()
  local e = queue[first]
  if not e then return end
  queue[first] = nil
  first = first + 1
  return unpack(e, 1, e.n)
end


local function replaceEvents()
  function love.event.pump()
    event.pump()
    local f, s = event.poll()
    local function move(name, ...)
      if not name then return false end
      enqueue(translate(name, ...))
      return true
    end
    while move(f(s)) do end
  end

  function love.event.poll() return pop end

  function love.event.wait()
    while first > last do
      love.event.pump()
      if first > last then love.timer.sleep(0.005) end
    end
    if queue[first][1] == "quit" then
      -- Programs waiting for a key would keep the window from being closed
      return "keypressed", "escape", "escape", false
    end
    return pop()
  end

  function love.event.clear()
    event.clear()
    queue, first, last = {}, 1, 0
  end

  function love.event.push(name, ...)
    if type(name) ~= "string" then
      error("bad argument #1 to 'push' (string expected)", 2)
    end
    enqueue(name, ...)
    return true
  end

  function love.event.quit(status) return love.event.push("quit", status or 0) end
end


------------------------------------------------------------------------- Audio

local function extendAudio()
  local newSource = love.audio.newSource
  function love.audio.newSource(source, kind)
    -- LÖVE 11 requires the type for everything except SoundData
    if kind == nil and not (type(source) == "userdata" and source:typeOf("SoundData")) then
      kind = "stream"
    end
    if kind == nil then return newSource(source) end
    return newSource(source, kind)
  end

  -- LÖVE 11 doesn't tell paused sources from stopped ones, nor which ones are
  -- active
  local registry = debug.getregistry()
  local Source, SoundData = registry.Source, registry.SoundData
  local play, pause, stop = Source.play, Source.pause, Source.stop
  local paused = setmetatable({}, { __mode = "k" })
  local active = {}

  function love.audio.getActiveSources()
    local list = {}
    for source in pairs(active) do
      if source:isPlaying() or paused[source] then list[#list + 1] = source end
    end
    active = {}
    for _, source in ipairs(list) do active[source] = true end
    return list
  end
  function love.audio.getActiveSourceCount() return #love.audio.getActiveSources() end
  love.audio.getSourceCount = love.audio.getActiveSourceCount

  function Source:play()
    love.audio.getActiveSources()     -- Forgets the ones which have ended
    paused[self], active[self] = nil, true
    return play(self)
  end
  function Source:pause()
    if self:isPlaying() then paused[self] = true end
    pause(self)
  end
  function Source:stop()
    paused[self] = nil
    stop(self)
    self:seek(0)
  end
  function Source:isPaused() return paused[self] == true end
  function Source:isStopped() return not self:isPlaying() and not paused[self] end
  function Source:resume() if paused[self] then return self:play() end end
  function Source:rewind() self:seek(0) end

  local function all(method, default)
    -- For sources as arguments, in a table or, without any, the default ones
    return function(...)
      local list = { ... }
      if #list == 0 then
        if not default then error("bad argument #1 (Source expected)", 2) end
        list = default()
      end
      for _, item in ipairs(list) do
        if type(item) == "table" then
          for _, source in ipairs(item) do source[method](source) end
        else
          item[method](item)
        end
      end
      return list
    end
  end
  love.audio.pause = all("pause", function()
    local list = {}
    for _, source in ipairs(love.audio.getActiveSources()) do
      if source:isPlaying() then list[#list + 1] = source end
    end
    return list
  end)
  local playAll = all("play")
  function love.audio.play(...) playAll(...) return true end
  love.audio.stop = all("stop", love.audio.getActiveSources)
  love.audio.resume = all("resume", love.audio.getActiveSources)
  love.audio.rewind = all("rewind", love.audio.getActiveSources)

  local setDistanceModel = love.audio.setDistanceModel
  function love.audio.setDistanceModel(model)
    return setDistanceModel((tostring(model):gsub(" ", "")))    -- "linear clamped" in 0.10
  end

  -- Too loud samples would wrap around
  local setSample = SoundData.setSample
  function SoundData:setSample(i, a, b)
    if b then return setSample(self, i, a, math.max(-1, math.min(1, b))) end
    return setSample(self, i, math.max(-1, math.min(1, a)))
  end
end


---------------------------------------------------------------------- The rest

local function toUnsigned(n) return n % 4294967296 end

local function addLua52()
  -- LoveDOS has Lua 5.2, LÖVE LuaJIT
  table.unpack = table.unpack or unpack
  table.pack = table.pack or function(...) return { n = select("#", ...), ... } end
  if bit32 then return end
  bit32 = {}
  for _, name in ipairs { "band", "bor", "bxor", "bnot", "lshift", "rshift", "arshift" } do
    local f, shift = bit[name], name:find("shift")
    bit32[name] = function(a, n, ...)
      if shift and n > 31 then return name == "arshift" and toUnsigned(bit.arshift(a, 31)) or 0 end
      if n == nil then return toUnsigned(f(a or -1)) end
      return toUnsigned(f(a, n, ...))
    end
  end
end


function modules.install()
  addLua52()
  love.mouse = m
  love.keyboard.isDown = isDown
  replaceEvents()
  if love.audio then extendAudio() end

  -- LÖVE 11's noise for two dimensions is larger than LoveDOS', which has the
  -- factor of LÖVE 0.10. Levels made from it have to be the same
  local noise = love.math.noise
  function love.math.noise(x, y, ...)
    if y and select("#", ...) == 0 then return 0.5 + (noise(x, y) - 0.5) * (40 / 45.23) end
    return noise(x, y, ...)
  end

  local RandomGenerator = debug.getregistry().RandomGenerator
  function RandomGenerator:clone()
    local copy = love.math.newRandomGenerator(self:getSeed())
    copy:setState(self:getState())
    return copy
  end

  -- LoveDOS has functions which LÖVE 11 warns about
  local warnings = love.hasDeprecationOutput()
  love.setDeprecationOutput(false)
  function love.hasDeprecationOutput() return warnings end
  function love.setDeprecationOutput(enable) warnings = enable and true or false end

  local mount = love.filesystem.mount
  function love.filesystem.mount(archive, mountpoint, ...)
    return mount(archive, mountpoint or "/", ...)
  end

  function love.getVersion() return "0.3.0" end
  function love.isVersionCompatible(major, minor)
    if type(major) == "string" then major, minor = major:match("^(%d+)%.(%d+)") end
    major, minor = tonumber(major), tonumber(minor or 0)
    if not major then error("expected a version such as \"11.0\"", 2) end
    return major == 0 and minor == 10 or major == 11
  end
  function love.system.getMemUsage() return collectgarbage("count") end
end


function modules.setTitle(title) window.setTitle(title) end

function modules.finish()
  -- After the functions written in Lua were added: LoveDOS draws the cursor
  mouse.setVisible(false)
  love.handlers.textinput = love.keyboard._filterTextInput(love.handlers.textinput)
end


return modules
