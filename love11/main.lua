--
-- Runs games made for LoveDOS with LÖVE 11.5:
--
--   love love11 [--aspect] <game directory> [arguments of the game]
--
-- See README.md.
--

local ffi = require("ffi")
local graphics = require("lovedos.graphics")
local modules = require("lovedos.modules")
local graphics3d = require("lovedos.graphics3d")
local fs = love.filesystem

ffi.cdef [[
int PHYSFS_mount(const char *dir, const char *mountPoint, int append);
int PHYSFS_unmount(const char *dir);
]]

local own = fs.getSource()            -- The directory of this file
local repository = own:gsub("[/\\]+%.?$", ""):match("^(.*)[/\\]") or "."


local function physfs()
  -- LÖVE only mounts files within the save directory. The library it uses can
  -- mount any; it is part of LÖVE's own library
  for _, name in ipairs { false, "love", "liblove-11.5.so", "liblove.so" } do
    local ok, lib = pcall(function()
      local lib = name and ffi.load(name) or ffi.C
      return lib.PHYSFS_mount and lib
    end)
    if ok and lib then return lib end
  end
  error("this version of LÖVE can't mount directories")
end


local function readFile(name)
  local file = io.open(repository .. "/" .. name, "rb")
  if not file then
    error("could not open " .. name .. ": love11 has to stay in LoveDOS' source directory")
  end
  local data = file:read("*a")
  file:close()
  return data
end


local function runEmbedded(name)
  -- The parts of LoveDOS which are written in Lua. They get the metatables of
  -- its classes from the registry, where LÖVE has its own ones
  local code = assert(loadstring(readFile("src/embed/" .. name), "=" .. name))
  local env = { debug = { getregistry = function() return require("lovedos.object").classes end } }
  setfenv(code, setmetatable(env, { __index = _G, __newindex = _G }))
  code()
end


local function parseArguments()
  -- Returns the game and the arguments LoveDOS would pass to love.load()
  local args, options = {}, {}
  for _, a in ipairs(love.arg.parseGameArguments(arg)) do
    if #args == 0 and a:sub(1, 2) == "--" then options[a] = true else args[#args + 1] = a end
  end
  return args, options
end


local function mountGame(lib, name)
  local dir = name:gsub("[/\\]+$", "")
  if not dir:match("^%a:") and not dir:match("^[/\\]") then
    dir = fs.getWorkingDirectory() .. "/" .. dir
  end
  -- Relative to the working directory, or else next to this directory
  for _, path in ipairs { dir, repository .. "/" .. name } do
    if lib.PHYSFS_mount(path, "/", 0) ~= 0 then return path end
  end
  error("could not open the game '" .. name .. "'")
end


local function runConf()
  local conf = {
    identity = nil, appendidentity = false, version = nil, console = false,
    accelerometerjoystick = true, externalstorage = false, gammacorrect = false,
    audio = { mic = false, mixwithsystem = true },
    window = { title = "Untitled", width = 320, height = 200, fullscreen = true, vsync = 1 },
    modules = {},
  }
  for _, name in ipairs { "audio", "data", "event", "font", "graphics", "image", "joystick",
                          "keyboard", "math", "mouse", "physics", "sound", "system", "thread",
                          "timer", "touch", "video", "window" } do
    conf.modules[name] = true
  end
  love.conf = nil
  if fs.getInfo("conf.lua", "file") then
    assert(fs.load("conf.lua"))()
    if love.conf then love.conf(conf) end
  end
  return conf
end


function love.errorhandler(msg)
  local text = "Error\n\n" .. tostring(msg) .. "\n" .. debug.traceback("", 2):gsub("\t", "  ")
  print(text)
  local g = love.graphics
  g.reset()
  local m = select(4, g.getColor()) / 255
  pcall(g.setBackgroundColor, 89 * m, 157 * m, 220 * m)
  return function()
    love.event.pump()
    for name, a in love.event.poll() do
      if name == "quit" or name == "keypressed" and a == "escape" then return 1 end
    end
    g.clear()
    g.printf(text, 6, 6, 308)
    g.present()
    love.timer.sleep(0.05)
  end
end


local args, options = parseArguments()
if options["--aspect"] then graphics.aspect = 1.2 end

graphics.init(readFile("src/embed/font.ttf"))
love.graphics, love.graphics3d = graphics.api, graphics3d
modules.install()
for _, name in ipairs { "graphics.lua", "input.lua", "math.lua", "system.lua" } do
  runEmbedded(name)
end
modules.finish()


function love.run()
  if love.load then love.load(args) end
  if love.timer then love.timer.step() end
  return function()
    love.event.pump()
    for name, a, b, c, d, e, f in love.event.poll() do
      if name == "quit" and not (love.quit and love.quit()) then return a or 0 end
      love.handlers[name](a, b, c, d, e, f)
    end
    local dt = love.timer and love.timer.step() or 0
    if love.update then love.update(dt) end
    if love.graphics then
      love.graphics.origin()
      love.graphics.clear()
      if love.draw then love.draw() end
      love.graphics.present()
    end
    if love.timer then love.timer.sleep(0.001) end
  end
end


if not args[1] then
  function love.draw()
    love.graphics.print("usage: love love11 [--aspect] <game> [arguments]\n\n" ..
                        "for example: love love11 demo", 20, 80)
  end
  return
end

-- Only the game's files are visible to it, which also has a main.lua
local lib = physfs()
local source = mountGame(lib, args[1])
lib.PHYSFS_unmount(own)
function fs.getSource() return source end
package.loaded.conf, package.loaded.main = nil, nil

local conf = runConf()
graphics.setCompatibility(tonumber(tostring(conf.version):match("^(%d+)%.")) or 0)
love.graphics.reset()
fs.setIdentity(conf.identity or "lovedos")
modules.setTitle(conf.window.title or "Untitled")
-- Unlike in LoveDOS vsync is on unless the game turns it off
if conf.window.vsync == 0 or conf.window.vsync == false then love.window.setVSync(0) end
for name, enabled in pairs(conf.modules) do
  if enabled == false then love[name] = nil end
end

if not fs.getInfo("main.lua", "file") then error("there is no main.lua in " .. source) end
assert(fs.load("main.lua"))()
