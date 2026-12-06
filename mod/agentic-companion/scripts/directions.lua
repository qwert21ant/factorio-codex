-- The directions an entity prototype can face, and the one the game gives a
-- requested direction. The runtime API has no list of directions, so it is
-- read from what the prototype does give:
--   supports_direction false or the not-rotatable flag   0 only
--   the building-direction-16-way flag                   0-15
--   the building-direction-8-way flag                    0, 2, ..., 14
--   a two-direction entity                               0 and 4
--   anything else                                        0, 4, 8, 12
-- Two-direction entities are those the engine builds facing north or east
-- only: generators (the steam engine and turbine) and storage tanks by
-- type (a storage tank's two_direction_only is not readable at runtime),
-- and a fusion reactor whose two_direction_only is set. Such an entity
-- built facing south or west faces north or east (direction % 8); one that
-- cannot turn faces north whatever was asked.
local M = {}

local TWO_WAY_TYPES = { generator = true, ["storage-tank"] = true }

local function read(fn)
  local ok, value = pcall(fn)
  if ok then return value end
end

local function has_flag(proto, flag)
  return read(function() return proto.has_flag(flag) end) == true
end

local function range(from, to, step)
  local out = {}
  for d = from, to, step do out[#out + 1] = d end
  return out
end

-- Whether the prototype builds facing north or east only.
function M.two_way(proto)
  local kind = read(function() return proto.type end)
  if TWO_WAY_TYPES[kind] then return true end
  return kind == "fusion-reactor" and read(function() return proto.two_direction_only end) == true
end

-- The directions (0-15, 0 north, 4 east) the prototype can face, in order.
function M.of(proto)
  if read(function() return proto.supports_direction end) == false or has_flag(proto, "not-rotatable") then
    return { 0 }
  end
  if has_flag(proto, "building-direction-16-way") then return range(0, 15, 1) end
  if has_flag(proto, "building-direction-8-way") then return range(0, 14, 2) end
  if M.two_way(proto) then return { 0, 4 } end
  return { 0, 4, 8, 12 }
end

-- The direction the game gives the prototype when asked for `requested`
-- (0-15): the same when it can face it, north when it cannot turn, north or
-- east for a two-direction entity asked to face south or west; nil when
-- the request is none of its directions and the game's answer is not
-- known (a diagonal for a four-direction entity). Also its directions.
function M.resolve(proto, requested)
  requested = math.floor(tonumber(requested) or 0) % 16
  local list = M.of(proto)
  for _, d in ipairs(list) do if d == requested then return requested, list end end
  if #list == 1 then return 0, list end
  if #list == 2 and list[2] == 4 and requested % 4 == 0 then return requested % 8, list end
  return nil, list
end

-- A warning row for a placement the game would build facing another way
-- than requested, or nil: {requested, will_face (nil when unknown),
-- directions, note}.
function M.warning(proto, requested)
  requested = math.floor(tonumber(requested) or 0) % 16
  local will_face, list = M.resolve(proto, requested)
  if will_face == requested then return nil end
  local name = read(function() return proto.name end) or "entity"
  local note
  if will_face then
    note = string.format("a %s faces only %s: built with direction %d it faces %d", name,
      table.concat(list, ", "), requested, will_face)
  else
    note = string.format("direction %d is none of the %s's directions (%s)", requested, name, table.concat(list, ", "))
  end
  return { requested = requested, will_face = will_face, directions = list, note = note }
end

return M
