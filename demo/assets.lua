--
-- Everything the demo shows and plays is generated here, so that it doesn't
-- need any image or sound files
--

local assets = {}
local g = love.graphics
local RATE = 22050 -- Other sample rates cost twice as much CPU time to mix


-- LoveDOS has a palette of 255 colors: use a fixed set of them
assets.colors = {
  black = { 0, 0, 0 },       white = { 1, 1, 1 },      grey = { .55, .55, .6 },
  dark = { .1, .1, .2 },     panel = { .2, .2, .35 },  red = { .9, .2, .3 },
  pink = { 1, .6, .7 },      orange = { 1, .6, .1 },   yellow = { 1, .9, .3 },
  green = { .3, .8, .4 },    cyan = { .3, .8, .9 },    blue = { .2, .4, .9 },
  purple = { .6, .3, .8 },
}
local colors = assets.colors


local function fromRows(rows, key)
  -- Creates an image from strings; characters not in `key` are transparent
  local img = g.newCanvas(#rows[1], #rows)
  for y, row in ipairs(rows) do
    for x = 1, #row do
      img:setPixel(x - 1, y - 1, key[row:sub(x, x)])
    end
  end
  return img
end


function assets.newHeart()
  return fromRows({
    "..rrr.....rrr..",
    ".rrrrr...rrrrr.",
    "rrpprrr.rrrrrrr",
    "rrpprrrrrrrrrrr",
    "rrprrrrrrrrrrrr",
    "rrrrrrrrrrrrrrr",
    ".rrrrrrrrrrrrr.",
    "..rrrrrrrrrrr..",
    "...rrrrrrrrr...",
    "....rrrrrrr....",
    ".....rrrrr.....",
    "......rrr......",
    ".......r.......",
  }, { r = colors.red, p = colors.pink })
end


function assets.newTiles()
  -- Four 8x8 tiles side by side, with a quad for each: sky, grass, earth and
  -- a flower
  local img = g.newCanvas(32, 8)
  img:renderTo(function()
    g.clear(colors.cyan)
    g.setColor(colors.orange)
    g.rectangle("fill", 8, 0, 16, 8)
    g.setColor(colors.green)
    g.rectangle("fill", 8, 0, 8, 3)
    g.points(9, 3, 12, 3, 13, 3, 15, 3)
    g.line(27, 4, 27, 7)
    g.setColor(colors.red)
    g.points(18, 2, 21, 5, 10, 6, 13, 5)
    g.rectangle("fill", 26, 2, 3, 3)
    g.setColor(colors.yellow)
    g.points(27, 3)
  end)
  local quads = {}
  for i = 1, 4 do quads[i] = g.newQuad((i - 1) * 8, 0, 8, 8) end
  return img, quads
end


function assets.newLogoFont()
  -- An ImageFont made from the built in font: the glyphs are separated by
  -- columns in the color of the top left pixel and colored by row
  local glyphs = "LoveDOS"
  local rowColors = { colors.yellow, colors.orange, colors.red, colors.purple }
  local font = g.newFont(32)
  local w, h = 1, font:getHeight()
  for c in glyphs:gmatch(".") do w = w + font:getWidth(c) + 1 end
  local text = g.newCanvas(w, h)
  local separators = { [0] = true }
  text:renderTo(function()
    local x = 1
    g.setFont(font)
    g.setColor(colors.white)
    for c in glyphs:gmatch(".") do
      g.print(c, x, 0)
      x = x + font:getWidth(c) + 1
      separators[x - 1] = true
    end
    g.setFont()
  end)
  local img = g.newCanvas(w, h)
  for y = 0, h - 1 do
    local color = rowColors[math.floor(y / h * #rowColors) + 1]
    for x = 0, w - 1 do
      if separators[x] then
        img:setPixel(x, y, colors.blue)
      elseif text:getPixel(x, y) then
        img:setPixel(x, y, color)
      else
        img:setPixel(x, y) -- transparent
      end
    end
  end
  return g.newImageFont(img, glyphs)
end


function assets.newSound(duration, f)
  -- A 16 bit mono SoundData; `f(t)` returns the sample at the time `t`
  local n = math.floor(duration * RATE)
  local data = love.sound.newSoundData(n, RATE, 16, 1)
  for i = 0, n - 1 do data:setSample(i, f(i / RATE)) end
  return data
end


function assets.newJump()
  return assets.newSound(0.15, function(t)
    return 0.4 * (1 - t / 0.15) * math.sin(2 * math.pi * (300 + 2000 * t) * t)
  end)
end


function assets.newHum()
  -- 20 periods of a sawtooth of 100 samples, which loop seamlessly
  return assets.newSound(2000 / RATE, function(t)
    return 0.5 * ((t * RATE / 100) % 1) - 0.25
  end)
end


function assets.newNotes()
  -- Short plucked notes of a pentatonic scale
  local notes = {}
  for i, freq in ipairs { 262, 294, 330, 392, 440 } do
    notes[i] = assets.newSound(0.1, function(t)
      return 0.4 * (1 - t / 0.1) * math.sin(2 * math.pi * freq * t)
    end)
  end
  return notes
end


function assets.writeSong(filename)
  -- Writes a tracker module (a ProTracker .mod with 4 channels) playing an
  -- arpeggio over four chords. Each note has a period, which is inversely
  -- proportional to its frequency
  local function u16(n) return string.char(math.floor(n / 256), n % 256) end
  local function sample(length, volume, loop)
    return ("\0"):rep(22) .. u16(length / 2) .. "\0" .. string.char(volume) ..
           u16(0) .. u16(loop and length / 2 or 1)
  end
  local chords = {
    { bass = 508, 254, 214, 170 }, -- A minor
    { bass = 640, 320, 254, 214 }, -- F major
    { bass = 856, 428, 339, 285 }, -- C major
    { bass = 570, 285, 226, 190 }, -- G major
  }
  local square = ("\48"):rep(16) .. ("\208"):rep(16)
  local triangle, noise = {}, {}
  for i = 0, 31 do
    triangle[i + 1] = string.char((math.abs(i - 16) * 12 - 96) % 256)
  end
  for i = 1, 1000 do
    noise[i] = string.char(math.floor((math.random() * 2 - 1) * 90 * (1 - i / 1000)) % 256)
  end

  local out = {
    "LoveDOS demo" .. ("\0"):rep(8),
    sample(32, 40, true), sample(32, 64, true), sample(1000, 30, false),
    ("\0"):rep(30 * 28),
    "\1\127" .. ("\0"):rep(128), "M.K.",
  }
  local function note(period, instrument, effect, param)
    out[#out + 1] = string.char(math.floor(period / 256), period % 256,
                                instrument * 16 + effect, param)
  end
  for row = 0, 63 do
    local chord = chords[math.floor(row / 16) + 1]
    -- Effect 0xA slides the volume down, so that the notes fade out
    note(chord[(row % 3) + 1], 1, 0xA, 4)
    if row % 8 == 0 then note(chord[1 + row / 8 % 3], 1, 0xA, 1)
    else note(0, 0, 0xA, 1) end
    if row % 16 % 6 == 0 then note(chord.bass, 2, 0xA, 2)
    else note(0, 0, 0xA, 2) end
    if row % 4 == 0 then note(row % 8 == 0 and 428 or 214, 3, 0, 0)
    else note(0, 0, 0, 0) end
  end
  out[#out + 1] = square .. table.concat(triangle) .. table.concat(noise)
  love.filesystem.write(filename, table.concat(out))
end


return assets
