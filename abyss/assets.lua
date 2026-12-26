--
-- Loads the graphics and sounds, and builds the meshes. The files are made by
-- the scripts in tools/
--

local g, g3 = love.graphics, love.graphics3d
local assets = {}


local function split(filename, w, h)
  -- Cuts an image into tiles and makes a texture of each. Returns their ids
  -- and the images
  local img = g.newImage(filename)
  local ids, images = {}, {}
  for y = 0, img:getHeight() - h, h do
    for x = 0, img:getWidth() - w, w do
      local tile = g.newCanvas(w, h)
      tile:paste(img, 0, 0, x, y, w, h)
      ids[#ids + 1] = g3.newTexture(tile)
      images[#images + 1] = tile
    end
  end
  return ids, images
end


local function box(sx, sy, h, side, top)
  -- A box standing on the ground, centred
  local x, y = sx / 2, sy / 2
  return g3.newMesh({
    -x, -y, h, x, -y, h, x, y, h, -x, y, h,
    -x, -y, 0, x, -y, 0, x, y, 0, -x, y, 0,
  }, {
    { 1, 2, 3, 4, texture = top or side },
    { 2, 1, 5, 6, texture = side }, { 3, 2, 6, 7, texture = side },
    { 4, 3, 7, 8, texture = side }, { 1, 4, 8, 5, texture = side },
    { 8, 7, 6, 5, texture = side },
  })
end


local function prism(n, rings, texture, cap)
  -- A body with n sides; `rings` has the radius and height of each ring,
  -- from the bottom to the top, which is closed if `cap` is set
  local v, faces = {}, {}
  for _, ring in ipairs(rings) do
    for i = 0, n - 1 do
      local a = (i + 0.5) / n * 2 * math.pi
      v[#v + 1] = math.cos(a) * ring[1]
      v[#v + 1] = math.sin(a) * ring[1]
      v[#v + 1] = ring[2]
    end
  end
  for r = 1, #rings - 1 do
    local a, b = (r - 1) * n, r * n
    local h = (rings[r + 1][2] - rings[r][2]) * 64
    for i = 1, n do
      local k = i % n + 1
      -- Clockwise from outside: the angle grows clockwise as seen from above
      -- which is from right to left as seen from the side
      local u0, u1 = (i - 1) * 32, i * 32
      faces[#faces + 1] = { b + k, b + i, a + i, a + k, texture = texture,
                            uv = { u0, 0, u1, 0, u1, h } }
    end
  end
  if cap then
    local face = { texture = texture }
    for i = 1, n do face[i] = (#rings - 1) * n + i end
    faces[#faces + 1] = face
  end
  return g3.newMesh(v, faces)
end


function assets.load()
  -- All colors first, so that the textures are shaded with the full palette
  g.newImage("gfx/palette.png")
  local glow = g.newImage("gfx/glow.png")
  for x = 0, glow:getWidth() - 1 do g3.setGlow(glow:getPixel(x, 0)) end
  g3.setShade(6 / 255, 8 / 255, 14 / 255)

  local names = {
    "brick", "mossy", "sandstone", "rock", "flags", "tiles", "moss", "beams",
    "darkrock", "planks", "door", "portcullis", "banner", "inscription",
    "lever", "leverOn", "water", "water2", "water3", "water4",
    "lava", "lava2", "lava3", "lava4", "purple", "slabs",
  }
  local tex = {}
  local walls = split("gfx/walls.png", 64, 64)
  for i, name in ipairs(names) do tex[name] = walls[i] end
  tex.torch = split("gfx/torch.png", 32, 64)[1]
  tex.goblin = split("gfx/goblin.png", 64, 64)[1]
  local items, images = split("gfx/items.png", 32, 32)
  for i, name in ipairs { "potion", "key", "gem", "skull", "mushroom" } do
    tex[name] = items[i]
    assets[name] = images[i]
  end
  g3.prepareWater(tex.water)
  assets.tex = tex
  assets.panel = g.newImage("gfx/panel.png")

  -- The gem's faces are plain glowing colors
  local rune = {}
  for i = 1, 4 do
    local img = g.newCanvas(8, 8)
    local r, gg, b = glow:getPixel(6 + i, 0)
    img:mapPixel(function() return r, gg, b end)
    rune[i] = g3.newTexture(img)
  end
  assets.mesh = {
    column = prism(8, { { 0.34, 0 }, { 0.34, 0.18 }, { 0.24, 0.26 }, { 0.24, 2.7 },
                        { 0.36, 2.85 }, { 0.36, 3 } }, tex.sandstone),
    pedestal = prism(8, { { 0.3, 0 }, { 0.3, 0.1 }, { 0.17, 0.16 }, { 0.17, 0.42 },
                          { 0.27, 0.5 }, { 0.27, 0.55 } }, tex.slabs, true),
    plank = box(1, 0.8, 0.08, tex.planks),
    post = box(0.08, 0.08, 0.5, tex.planks),
    crate = box(0.5, 0.5, 0.5, tex.planks),
  }
  -- Things on walls: a picture of one tile which looks north (up on the map).
  -- Unlike in Ultima Underworld they don't belong to the wall's texture and
  -- can be put anywhere
  for _, name in ipairs { "banner", "inscription", "lever", "leverOn" } do
    assets.mesh[name] = g3.newMesh({
      0.5, 0, 1, -0.5, 0, 1, -0.5, 0, 0, 0.5, 0, 0,
    }, { { 1, 2, 3, 4, texture = tex[name] } })
  end
  -- An octahedron
  local r, h = 0.13, 0.2
  local faces = {}
  for i = 0, 3 do
    local a, b = i + 1, (i + 1) % 4 + 1
    faces[#faces + 1] = { 5, b, a, texture = rune[i % 4 + 1] }
    faces[#faces + 1] = { 6, a, b, texture = rune[(i + 1) % 3 + 1] }
  end
  -- Corners in counterclockwise order, seen from above
  assets.mesh.gem = g3.newMesh({ r, 0, 0, 0, -r, 0, -r, 0, 0, 0, r, 0,
                                 0, 0, h, 0, 0, -h }, faces)

  assets.sounds = {}
  if love.audio then
    for _, name in ipairs { "step1", "step2", "door", "splash", "take", "drip",
                            "hit", "swing", "growl", "click" } do
      assets.sounds[name] = love.audio.newSource("snd/" .. name .. ".wav", "static")
    end
  end
end


function assets.play(name, x, y)
  -- Plays a sound at a position, or at the listener's if there is none
  local s = assets.sounds[name]
  if not s then return end
  s:stop()
  if x then
    s:setRelative(false)
    s:setPosition(x, y, 0)
  else
    s:setRelative(true)
    s:setPosition(0, 0, 0)
  end
  s:play()
end


return assets
