--
-- Classes and argument checks, like src/luaobj.c and Lua's auxiliary library
--

local object = { classes = {} }


function object.class(name, ...)
  -- The methods are in the metatable itself. The further arguments are the
  -- names of the classes it is derived from
  local C = {}
  C.__index = C
  local types = { [name] = true, Object = true }
  for _, super in ipairs { ... } do types[super] = true end
  function C.type() return name end
  function C.typeOf(_, other) return types[other] or false end
  function C.release(self)
    if self.released or object.isUsed(self) then return false end
    self.released = true
    return true
  end
  object.classes[name] = C
  return C
end


function object.isUsed() return false end   -- Set by graphics.lua


function object.is(v, C)
  return type(v) == "table" and getmetatable(v) == C and not v.released
end


function object.check(v, C, i)
  if not object.is(v, C) then
    error(("bad argument #%d (%s expected, got %s)"):format(i, C.type(),
          type(v) == "table" and v.released and "released object" or type(v)), 3)
  end
  return v
end


function object.num(v, i, default)
  -- A number, or `default` if there is none
  if v == nil and default ~= nil then return default end
  local n = (type(v) == "number" or type(v) == "string") and tonumber(v)
  if not n then
    error(("bad argument #%d (number expected, got %s)"):format(i, type(v)), 3)
  end
  return n
end


function object.option(v, i, names, default)
  if v == nil then v = default end
  if type(v) ~= "string" or not names[v] then
    error(("bad argument #%d (invalid option '%s')"):format(i, tostring(v)), 3)
  end
  return v
end


function object.trunc(x)
  -- Like a cast to int
  return x < 0 and math.ceil(x) or math.floor(x)
end


return object
