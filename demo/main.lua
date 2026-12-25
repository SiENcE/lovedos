--
-- LoveDOS demo: a tour of what LoveDOS can do. Run it with `love demo`.
--
-- Each page is a table with a title, a line of help and any of the functions
-- enter(), leave(), update(dt), draw(), keypressed(key), textinput(text),
-- mousepressed(x, y, button), mousereleased(), mousemoved(x, y) and
-- wheelmoved(x, y)
--

local assets = require("assets")
local g = love.graphics
local colors = assets.colors

local pages = {}
local current = 1
local time = 0

local function addPage(page) pages[#pages + 1] = page end

local function label(text, x, y, color)
  g.setColor(color or colors.white)
  g.print(text, x, y)
end


---------------------------------------------------------------------- Shapes
do
  local star = {}
  for i = 0, 9 do
    local r = i % 2 == 0 and 24 or 10
    local a = i / 10 * 2 * math.pi - math.pi / 2
    star[#star + 1] = math.cos(a) * r
    star[#star + 1] = math.sin(a) * r
  end
  local dots = {}
  for i = 1, 100 do dots[i] = { math.random(0, 71), math.random(0, 47) } end

  addPage {
    title = "Shapes",
    help = "All drawn in software, 320x200 in 256 colors",
    draw = function()
      label("rectangle", 8, 18)
      g.setColor(colors.blue)
      g.rectangle("fill", 8, 30, 40, 30)
      g.setColor(colors.cyan)
      g.rectangle("line", 24, 40, 48, 36)

      label("circle, ellipse", 88, 18)
      g.setColor(colors.green)
      g.circle("fill", 112, 52, 20)
      g.setColor(colors.yellow)
      g.ellipse("line", 128, 52, 32, 12 + 8 * math.sin(time * 2))

      label("arc", 176, 18)
      local mouth = 0.4 + 0.35 * math.sin(time * 6)
      g.setColor(colors.yellow)
      g.arc("fill", 200, 52, 22, mouth, 2 * math.pi - mouth)

      label("points", 240, 18)
      g.setColor(colors.white)
      g.push()
      g.translate(240, 30)
      g.points(dots)
      g.pop()

      label("polygon", 8, 92)
      g.push()
      g.translate(40, 132)
      g.setColor(colors.orange)
      g.polygon("fill", star)
      g.setColor(colors.white)
      g.polygon("line", star)
      g.pop()

      label("line, setLineWidth", 88, 92)
      for i = 1, 5 do
        g.setColor(i % 2 == 0 and colors.pink or colors.red)
        g.setLineWidth(i)
        g.line(88, 100 + i * 11, 160, 100 + i * 11 + 8 * math.sin(time * 2 + i))
      end
      g.setLineWidth(1)

      label("a polyline", 200, 92)
      local wave = {}
      for x = 0, 104, 4 do
        wave[#wave + 1] = 200 + x
        wave[#wave + 1] = 134 + 20 * math.sin(x / 12 + time * 4)
      end
      g.setColor(colors.cyan)
      g.line(wave)
    end,
  }
end


---------------------------------------------------------------------- Images
do
  local heart, tiles, quads, batch
  local modes = { "normal", "fast", "color", "and", "or" }
  local COLUMNS = 42

  addPage {
    title = "Images",
    help = "newCanvas, newQuad, draw, newSpriteBatch, setScissor",
    load = function()
      heart = assets.newHeart()
      tiles, quads = assets.newTiles()
      -- A tile map in a SpriteBatch is drawn with a single call. It is one
      -- pattern of 40 columns; the first ones are repeated for scrolling
      batch = g.newSpriteBatch(tiles, COLUMNS * 6)
      for x = 0, COLUMNS - 1 do
        local ground = 3 + math.floor(1.5 * math.sin((x % 40) / 40 * 4 * math.pi))
        for y = 0, 5 do
          local tile = y < ground and 1 or y == ground and 2 or 3
          if y == ground - 1 and x % 5 == 2 then tile = 4 end
          batch:add(quads[tile], x * 8, y * 8)
        end
      end
    end,
    draw = function()
      label("draw", 8, 18)
      g.draw(heart, 12, 40)
      label("mirrored", 48, 18)
      g.draw(heart, 76, 40, 0, -1, 1)
      label("scaled", 112, 18)
      local scale = 2 + math.sin(time * 3)
      g.draw(heart, 130, 46, 0, scale, scale, 7, 6)
      label("rotated", 168, 18)
      g.draw(heart, 188, 46, time * 2, 2, 2, 7, 6)
      label("quads", 232, 18)
      for i, quad in ipairs(quads) do
        g.draw(tiles, quad, 220 + i * 12, 40, 0, 1, i == 2 and 2 or 1)
      end

      for i, mode in ipairs(modes) do
        local x = 8 + (i - 1) * 62
        label(mode, x, 74)
        g.setColor(colors.blue)
        g.rectangle("fill", x, 86, 28, 20)
        g.setColor(colors.green)
        g.rectangle("fill", x + 28, 86, 28, 20)
        g.setColor(colors.yellow) -- Used by "color"
        g.setBlendMode(mode)
        g.draw(heart, x + 20, 90)
        g.setBlendMode()
      end

      label("SpriteBatch of " .. batch:getCount() .. " tiles in a scissor", 8, 116)
      g.setScissor(8, 128, 304, 48)
      g.draw(batch, 8 - math.floor(time * 30) % 320, 128)
      g.draw(batch, 328 - math.floor(time * 30) % 320, 128)
      g.setScissor()
      g.setColor(colors.white)
      g.rectangle("line", 7, 127, 306, 50)
    end,
  }
end


------------------------------------------------------------------------ Text
do
  local logo, big, paragraph, scroller
  local aligns = { "left", "center", "right", "justify" }
  local text = "Text can be wrapped and aligned with printf."

  addPage {
    title = "Text",
    help = "print, printf, newFont, newImageFont, newText",
    load = function()
      logo = assets.newLogoFont()
      big = g.newFont(16)
      scroller = g.newText(g.getFont(), "This scroller is a Text object: it " ..
        "is laid out and rendered only once, so drawing it is several times " ..
        "faster than printing the text again in every frame.")
    end,
    draw = function()
      g.setFont(logo)
      local x = 8
      for i, c in ipairs { "L", "o", "v", "e", "D", "O", "S" } do
        g.print(c, x, 20 + 4 * math.sin(time * 4 + i * 0.6))
        x = x + logo:getWidth(c)
      end
      g.setFont()
      label("ImageFont", x + 8, 32, colors.grey)

      g.setFont(big)
      label("A TrueType font, 16 points", 8, 57, colors.yellow)
      g.setFont()

      for i, align in ipairs(aligns) do
        local left = 8 + (i - 1) * 78
        g.setColor(colors.panel)
        g.rectangle("fill", left, 90, 70, 60)
        label(align, left, 80, colors.grey)
        g.setColor(colors.white)
        g.printf(text, left + 3, 93, 64, align)
      end

      local width = scroller:getWidth() + 304
      g.setScissor(8, 160, 304, 14)
      g.setColor(colors.cyan)
      g.draw(scroller, 312 - math.floor(time * 50) % width, 162)
      g.setScissor()
    end,
  }
end


----------------------------------------------------------------------- Audio
do
  local jump, hum, music, notes, melody
  local available = true
  local playMelody = false
  local angle, lastNote = 0, 3
  local pitch = 1

  local function state(source)
    return source:isPlaying() and "playing" or source:isPaused() and "paused"
           or "stopped"
  end

  local function toggle(source)
    if source:isPlaying() then source:pause()
    else available = source:play() end
  end

  local function feedMelody()
    -- Queue a random walk through the scale whenever a buffer is free
    while melody:getFreeBufferCount() > 0 do
      lastNote = math.max(1, math.min(#notes, lastNote + love.math.random(-2, 2)))
      melody:queue(notes[lastNote])
    end
  end

  addPage {
    title = "Audio",
    help = "1-4: play   up/down: volume   +/-: pitch of 1",
    load = function()
      jump = love.audio.newSource(assets.newJump())
      hum = love.audio.newSource(assets.newHum())
      hum:setLooping(true)
      hum:setAttenuationDistances(2, 100)
      notes = assets.newNotes()
      melody = love.audio.newQueueableSource(22050, 16, 1, 4)
      melody:setVolume(0.6)
      assets.writeSong("song.mod")
      music = love.audio.newSource("song.mod")
      music:setLooping(true)
      music:setVolume(0.7)
    end,
    leave = function()
      -- The music keeps playing on the other pages
      hum:pause()
      playMelody = false
      melody:stop()
    end,
    update = function(dt)
      angle = angle + dt * 1.5
      hum:setPosition(6 * math.cos(angle), 3 * math.sin(angle))
      if playMelody then
        feedMelody()
        if not melody:isPlaying() then available = melody:play() end
      end
    end,
    draw = function()
      if not available then
        label("No Sound Blaster 16 found: check the BLASTER variable", 8, 18,
              colors.red)
      else
        label("Sound Blaster 16, 22050Hz stereo", 8, 18, colors.grey)
      end
      label("1  Sound effect from a SoundData, pitch " ..
            ("%.1f"):format(pitch), 8, 34)
      label("2  Tracker music: song.mod is " .. state(music), 8, 48)
      g.setColor(colors.panel)
      g.rectangle("fill", 22, 60, 200, 6)
      g.setColor(colors.green)
      g.rectangle("fill", 22, 60, 200 * music:tell() / music:getDuration(), 6)
      label("3  Generated melody (queueable source): " ..
            (playMelody and "playing" or "stopped"), 8, 74)
      for i = 1, #notes do
        g.setColor(playMelody and i == lastNote and colors.yellow or colors.panel)
        g.rectangle("fill", 22 + (i - 1) * 16, 86, 14, 6)
      end
      label("4  Positional audio: " .. state(hum), 8, 100)

      -- The listener and the source moving around it
      local x, y = hum:getPosition()
      g.setColor(colors.panel)
      g.ellipse("line", 110, 145, 60, 30)
      label("you", 102, 141)
      g.setColor(hum:isPlaying() and colors.yellow or colors.grey)
      g.circle("fill", 110 + x * 10, 145 + y * 10, 4)

      local volume = love.audio.getVolume()
      label("volume", 264, 100)
      g.setColor(colors.panel)
      g.rectangle("fill", 272, 112, 14, 60)
      g.setColor(colors.green)
      g.rectangle("fill", 272, 172 - volume * 60, 14, volume * 60)
      label("active: " .. love.audio.getActiveSourceCount(), 190, 164, colors.grey)
    end,
    keypressed = function(key)
      if key == "1" then
        jump:stop()
        available = jump:play()
      elseif key == "2" then
        toggle(music)
      elseif key == "3" then
        playMelody = not playMelody
        if not playMelody then melody:stop() end
      elseif key == "4" then
        toggle(hum)
      elseif key == "up" or key == "down" then
        local volume = love.audio.getVolume() + (key == "up" and 0.1 or -0.1)
        love.audio.setVolume(math.max(0, math.min(1, volume)))
      elseif key == "+" or key == "=" or key == "-" then
        pitch = math.max(0.5, math.min(2, pitch + (key == "-" and -0.1 or 0.1)))
        jump:setPitch(pitch)
      end
    end,
  }
end


----------------------------------------------------------------------- Input
do
  local text, lastEvent, wheel = "", "none", 0
  local cursor
  local rows = { "qwertyuiop", "asdfghjkl", "zxcvbnm" }

  addPage {
    title = "Input",
    help = "Type something, move and click the mouse",
    load = function()
      cursor = love.mouse.newCursor(assets.newHeart(), 7, 12)
    end,
    enter = function()
      love.mouse.setCursor(cursor)
      love.mouse.setVisible(true)
      love.keyboard.setKeyRepeat(true)
    end,
    leave = function()
      love.mouse.setVisible(false)
      love.mouse.setCursor()
      love.keyboard.setKeyRepeat(false)
    end,
    draw = function()
      label("keyboard.isDown", 8, 18, colors.grey)
      for r, row in ipairs(rows) do
        for i = 1, #row do
          local key = row:sub(i, i)
          local x, y = 8 + (r - 1) * 5 + (i - 1) * 15, 30 + (r - 1) * 15
          g.setColor(love.keyboard.isDown(key) and colors.red or colors.panel)
          g.rectangle("fill", x, y, 13, 13)
          label(key, x + 4, y + 2)
        end
      end
      label("last key: " .. lastEvent, 176, 34)

      label("textinput", 8, 82, colors.grey)
      g.setColor(colors.panel)
      g.rectangle("fill", 8, 94, 304, 14)
      label(text .. (time % 1 < 0.5 and "_" or ""), 11, 97)

      local x, y = love.mouse.getPosition()
      label("mouse", 8, 118, colors.grey)
      label(("position %d, %d   wheel %d"):format(x, y, wheel), 8, 130)
      for button = 1, 3 do
        g.setColor(love.mouse.isDown(button) and colors.red or colors.panel)
        g.rectangle("fill", 176 + button * 18, 128, 15, 13)
        label(button, 181 + button * 18, 130)
      end

      label("joystick", 8, 150, colors.grey)
      local joystick = love.joystick.getJoysticks()[1]
      if joystick then
        label(("axes %.2f, %.2f   button 1: %s"):format(joystick:getAxis(1),
              joystick:getAxis(2), tostring(joystick:isDown(1))), 8, 162)
      else
        label("none found at the gameport", 8, 162)
      end
    end,
    keypressed = function(key, code, isrepeat)
      lastEvent = key .. (isrepeat and " (repeat)" or "")
      if key == "backspace" then text = text:sub(1, -2) end
    end,
    textinput = function(t)
      if #text < 40 then text = text .. t end
    end,
    wheelmoved = function(x, y) wheel = wheel + y end,
  }
end


------------------------------------------------------------------------ Math
do
  local noise, curve, curvePoints, dragged, triangles, histogram
  local transform = love.math.newTransform()
  local greys = {}
  for i = 0, 15 do greys[i] = { i / 15, i / 15, i / 15 } end
  local triangleColors = { colors.red, colors.orange, colors.yellow, colors.green,
                           colors.cyan, colors.blue, colors.purple }

  local function randomize()
    local seed = love.math.random(1000)
    for y = 0, 31 do
      for x = 0, 31 do
        local v = love.math.noise(seed + x / 10, y / 10)
        noise:setPixel(x, y, greys[math.floor(v * 15.99)])
      end
    end
    histogram = {}
    for i = 1, 16 do histogram[i] = 0 end
    for i = 1, 200 do
      local bar = math.floor(love.math.randomNormal(2.5, 8.5))
      if histogram[bar] then histogram[bar] = histogram[bar] + 1 end
    end
  end

  addPage {
    title = "Math",
    help = "space: new random numbers   mouse: drag the curve's points",
    load = function()
      noise = g.newCanvas(32, 32)
      curve = love.math.newBezierCurve { 16, 160, 50, 100, 110, 172, 150, 116 }
      curvePoints = curve:render(4)
      triangles = love.math.triangulate {
        0, 0, 20, 14, 44, 0, 36, 24, 50, 48, 22, 38, 0, 50, 10, 24 }
      randomize()
    end,
    enter = function() love.mouse.setVisible(true) end,
    leave = function()
      love.mouse.setVisible(false)
      dragged = nil
    end,
    mousemoved = function(x, y)
      if dragged then
        curve:setControlPoint(dragged, x, y)
        curvePoints = curve:render(4)
      end
    end,
    draw = function()
      label("noise", 8, 18)
      g.draw(noise, 8, 30, 0, 1.5, 1.5)

      label("randomNormal", 72, 18)
      g.setColor(colors.green)
      for i, n in ipairs(histogram) do
        g.rectangle("fill", 68 + i * 5, 78 - n, 4, n)
      end

      label("triangulate", 168, 18)
      g.push()
      g.translate(170, 28)
      for i, triangle in ipairs(triangles) do
        g.setColor(triangleColors[(i - 1) % #triangleColors + 1])
        g.polygon("fill", triangle)
      end
      g.pop()

      label("Transform", 244, 18)
      transform:setTransformation(272, 54, time, 1 + 0.4 * math.sin(time))
      local square = {}
      for i, corner in ipairs { { -14, -14 }, { 14, -14 }, { 14, 14 }, { -14, 14 } } do
        square[i] = { transform:transformPoint(corner[1], corner[2]) }
      end
      g.setColor(colors.cyan)
      g.polygon("line", square)

      label("BezierCurve", 8, 88)
      g.setColor(colors.yellow)
      g.line(curvePoints)
      for i = 1, curve:getControlPointCount() do
        local x, y = curve:getControlPoint(i)
        g.setColor(i == dragged and colors.red or colors.white)
        g.rectangle("line", x - 3, y - 3, 7, 7)
      end
      local x, y = curve:evaluate((time / 3) % 1)
      g.setColor(colors.red)
      g.circle("fill", x, y, 3)
    end,
    keypressed = function(key)
      if key == "space" then randomize() end
    end,
    mousepressed = function(x, y)
      for i = 1, curve:getControlPointCount() do
        local px, py = curve:getControlPoint(i)
        if math.abs(px - x) < 6 and math.abs(py - y) < 6 then dragged = i end
      end
    end,
    mousereleased = function() dragged = nil end,
  }
end


---------------------------------------------------------------------- System
do
  local lines, status = {}, ""

  addPage {
    title = "System",
    help = "s: screenshot  m: message  c: event  v: vsync  e: error",
    load = function()
      -- Any event can be handled by adding a function to love.handlers
      love.handlers.demo = function(text) status = text end
    end,
    enter = function()
      local fs = love.filesystem
      fs.append("visits.txt", "The page was opened\r\n")
      local visits = 0
      for _ in fs.lines("visits.txt") do visits = visits + 1 end
      local encoded = love.data.encode("string", "base64", "Hello DOS")
      local packed = love.data.pack("string", "<i2 f", 386, 0.5)
      local number, half = love.data.unpack("<i2 f", packed)

      lines = {
        { "LoveDOS", love.getVersion() .. " on " .. love.system.getOS() },
        { "Game", tostring(fs.getSource()) },
        { "Files", #fs.getDirectoryItems("") .. " in the game and save directory" },
        { "Save directory", fs.getSaveDirectory() },
        { "visits.txt", "opened " .. visits .. " times, " .. fs.getInfo("visits.txt").size .. " bytes" },
        { "base64", encoded .. " = " .. love.data.decode("string", "base64", encoded) },
        { "pack", #packed .. " bytes = " .. number .. ", " .. half },
      }
      status = ""
    end,
    draw = function()
      for i, line in ipairs(lines) do
        label(line[1], 8, 6 + i * 13, colors.grey)
        label(line[2], 92, 6 + i * 13)
      end
      label("Memory", 8, 110, colors.grey)
      label(("%d KB"):format(love.system.getMemUsage()), 92, 110)
      label("VSync", 8, 123, colors.grey)
      label(love.window.getVSync() == 1 and "on" or "off", 92, 123)
      label(status, 8, 150, colors.yellow)
    end,
    keypressed = function(key)
      if key == "s" then
        g.captureScreenshot("shot.png")
        status = "Saved shot.png in the save directory"
      elseif key == "m" then
        g.setColor(colors.white)
        love.window.showMessageBox("showMessageBox", "This waits for a key.")
      elseif key == "c" then
        love.event.push("demo", "Received a custom event")
      elseif key == "v" then
        love.window.setVSync(1 - love.window.getVSync())
      elseif key == "e" then
        error("This is what an error in a game looks like. Escape quits.")
      end
    end,
  }
end


------------------------------------------------------------------- Main loop
local function call(name, ...)
  local f = pages[current][name]
  if f then f(...) end
end


local function openPage(n)
  call("leave")
  current = (n - 1) % #pages + 1
  call("enter")
end


function love.load()
  g.setBackgroundColor(colors.dark)
  -- Generating the graphics and sounds takes a while: about 3
  -- seconds on a 486DX2-66 and 13 on a 386DX-30
  for i, page in ipairs(pages) do
    g.clear()
    label("Loading " .. page.title .. "...", 8, 8)
    g.setColor(colors.green)
    g.rectangle("fill", 8, 22, 304 * i / #pages, 6)
    g.present()
    if page.load then page.load() end
  end
  call("enter")
end


function love.update(dt)
  time = time + dt
  call("update", dt)
end


function love.draw()
  call("draw")
  g.setColor(colors.panel)
  g.rectangle("fill", 0, 0, 320, 13)
  g.rectangle("fill", 0, 187, 320, 13)
  label(("%d/%d  %s"):format(current, #pages, pages[current].title), 4, 3, colors.yellow)
  label("left/right: page   escape: quit", 110, 3, colors.grey)
  label(love.timer.getFPS() .. " fps", 278, 3)
  label(pages[current].help, 4, 190)
end


function love.keypressed(key, ...)
  if key == "escape" then
    love.event.quit()
  elseif key == "right" or key == "pagedown" then
    openPage(current + 1)
  elseif key == "left" or key == "pageup" then
    openPage(current - 1)
  else
    call("keypressed", key, ...)
  end
end


for _, name in ipairs { "textinput", "mousepressed", "mousereleased", "mousemoved",
                        "wheelmoved" } do
  love[name] = function(...) call(name, ...) end
end
