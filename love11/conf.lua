function love.conf(t)
  t.identity = "lovedos"
  t.version = "11.5"
  t.window.title = "LoveDOS"
  t.window.width = 960                -- 320x200, three times as large
  t.window.height = 600
  t.window.resizable = true
  t.window.minwidth = 320
  t.window.minheight = 200
  t.modules.physics = false
  t.modules.video = false
end
