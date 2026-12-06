-- Rails of Factorio 2.0 and the arithmetic of laying them: which pieces
-- there are, the item and count each takes, the grid the game snaps each
-- one to, its two ends, and a route helper that chains pieces from a start
-- point through straight runs and turns.
--
-- Every number here was read from a native 2.0.77 game (base, space-age,
-- elevated-rails): pieces were created on a lab surface, their snapped
-- positions and LuaRailEnd locations read back, and each end's neighbours
-- found by creating every candidate piece around it and asking
-- get_connected_rail which one the game joins for each connection direction.
--
-- Facts the tables encode:
--   * Every piece is placed by the item "rail" (rail-ramp by "rail-ramp"),
--     taking straight 1, half-diagonal 2, curved A or B 3 rails; elevated
--     pieces cost the same rails (the ramp and the supports are their own
--     items). Directions are 8-way (0, 2, ..., 14); a straight or
--     half-diagonal piece reads direction % 8 back.
--   * The game snaps a piece's centre to a parity of the 2 x 2 rail grid
--     that depends on the piece and its direction (odd or even x, y),
--     the nearest such value, ties upward. Train stops snap to odd x and y.
--   * A rail end is a point and the direction (0-15) a train leaves through
--     it. Pieces join when one ends where the other begins facing back.
--     From an end, "straight", "left" and "right" each name exactly one
--     piece (EXTEND below, relative to the end point); a curve turns the
--     heading by one sixteenth of a turn (22.5 degrees).
--   * A 90 degree turn is four curves (A, B, B, A: 12 rails) and moves the
--     end 13 tiles along and 13 tiles across; a 45 degree turn from a
--     straight heading is two (A then B: 6 rails) and moves it 9 along and
--     4 across; a U-turn (180 degrees) is 8 curves and 26 tiles across.
local M = {}

-- Prototype type -> the piece kind its grid and ends follow.
local KIND = {
  ["straight-rail"] = "straight", ["elevated-straight-rail"] = "straight",
  ["half-diagonal-rail"] = "half", ["elevated-half-diagonal-rail"] = "half",
  ["curved-rail-a"] = "curve_a", ["elevated-curved-rail-a"] = "curve_a",
  ["curved-rail-b"] = "curve_b", ["elevated-curved-rail-b"] = "curve_b",
  ["rail-ramp"] = "ramp",
  ["legacy-straight-rail"] = "legacy", ["legacy-curved-rail"] = "legacy",
}
-- Kinds whose direction d and d + 8 are the same piece (read back as d % 8).
local HALF_TURN_SAME = { straight = true, half = true }
-- Rolling stock and the train's other entities, by prototype type.
local ROLLING = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }
local SIGNALS = { ["rail-signal"] = true, ["rail-chain-signal"] = true }
M.ROLLING_TYPES = ROLLING
M.SIGNAL_TYPES = SIGNALS

local function read(fn)
  local ok, value = pcall(fn)
  if ok then return value end
end

local function type_of(proto)
  if type(proto) == "string" then return proto end
  return read(function() return proto.type end)
end

-- The piece kind of a rail prototype (or its type name), else nil.
function M.kind(proto) return KIND[type_of(proto) or ""] end
function M.is_rail(proto) return KIND[type_of(proto) or ""] ~= nil end
function M.is_rolling_stock(proto) return ROLLING[type_of(proto) or ""] == true end
function M.is_signal(proto) return SIGNALS[type_of(proto) or ""] == true end
function M.is_train_stop(proto) return type_of(proto) == "train-stop" end
-- Rails, rolling stock, signals and stops: the train network's entities.
function M.is_train_entity(proto)
  local kind = type_of(proto) or ""
  return KIND[kind] ~= nil or ROLLING[kind] == true or SIGNALS[kind] == true or kind == "train-stop"
end

-- The item that places an entity prototype and how many of it one
-- placement takes (a curved rail takes 3 rails): items_to_place_this[1],
-- else the item of the entity's own name. nil when nothing places it.
function M.placing(proto)
  local items = read(function() return proto.items_to_place_this end)
  local first = type(items) == "table" and items[1] or nil
  if type(first) == "table" and type(first.name) == "string" then
    return first.name, math.max(1, math.floor(tonumber(first.count) or 1))
  end
  if type(first) == "string" then return first, 1 end
  local name = read(function() return proto.name end)
  if name and prototypes and prototypes.item and prototypes.item[name] then return name, 1 end
  return nil
end

-- What a build name means: an item that places something, or an entity
-- that some item places. Returns item name, entity prototype, items per
-- placement; nil when neither. An entity name wins over its item's own
-- place_result when they differ (curved-rail-a is placed by "rail", whose
-- place_result is the straight rail).
function M.resolve(name)
  if type(name) ~= "string" then return nil end
  local item = prototypes.item and prototypes.item[name]
  local result = item and read(function() return item.place_result end)
  if result then
    local _, count = M.placing(result)
    return name, result, count or 1
  end
  local entity = prototypes.entity and prototypes.entity[name]
  if entity then
    local placed_by, count = M.placing(entity)
    if placed_by and prototypes.item[placed_by] then return placed_by, entity, count end
  end
  return nil
end

-- --------------------------------------------------------------- the grid

-- Parity of a piece's centre, {x, y} with 1 odd and 0 even, by kind and
-- direction (0-14, even).
local function centre_parity(kind, d)
  if kind == "straight" then return (d % 8 == 2 or d % 8 == 6) and { 0, 0 } or { 1, 1 } end
  if kind == "half" or kind == "curve_b" then return { 1, 1 } end
  if kind == "curve_a" or kind == "ramp" then
    if d == 0 or d == 2 or d == 8 or d == 10 then return { 1, 0 } end
    return { 0, 1 }
  end
end
M.centre_parity = centre_parity

-- The nearest value of the parity, ties upward (the game's rounding).
local function to_parity(value, odd)
  if odd == 1 then return math.floor(value / 2) * 2 + 1 end
  return math.floor(value / 2 + 0.5) * 2
end
M.to_parity = to_parity

-- The direction the game keeps for a rail piece asked to face d: even
-- directions only; straight and half-diagonal pieces fold d + 8 onto d.
-- Returns the kept direction and, for an odd request, the note.
function M.normal_direction(kind, d)
  d = math.floor(tonumber(d) or 0) % 16
  local note
  if d % 2 == 1 then
    note = string.format("rails face 8 ways (0, 2, ..., 14); direction %d is none of them", d)
    d = d - 1
  end
  if HALF_TURN_SAME[kind] then d = d % 8 end
  -- A ramp faces 4 ways: 2 is read back as 0, 6 as 4 (2.0.77).
  if kind == "ramp" then d = d - d % 4 end
  return d, note
end

-- Where the game puts a rail piece (or a train stop) asked for at pos:
-- {x, y} on its grid, and whether that moved it. nil for other entities.
function M.snap(proto, pos, direction)
  local kind = M.kind(proto)
  local stop = M.is_train_stop(proto)
  if not kind and not stop then return nil end
  if kind == "legacy" then return nil end
  local parity
  if stop then parity = { 1, 1 } else
    local d = M.normal_direction(kind, direction)
    parity = centre_parity(kind, d)
  end
  local out = { x = to_parity(pos.x, parity[1]), y = to_parity(pos.y, parity[2]) }
  return out, out.x ~= pos.x or out.y ~= pos.y
end

-- Each piece's two ends from its centre, by kind and (normal) direction:
-- {dx, dy, direction a train leaves through it}.
local ENDS = {
  straight = { [0] = { { 0, -1, 0 }, { 0, 1, 8 } }, [2] = { { -1, 1, 10 }, { 1, -1, 2 } },
    [4] = { { 1, 0, 4 }, { -1, 0, 12 } }, [6] = { { -1, -1, 14 }, { 1, 1, 6 } } },
  half = { [0] = { { 1, 2, 7 }, { -1, -2, 15 } }, [2] = { { -1, 2, 9 }, { 1, -2, 1 } },
    [4] = { { -2, 1, 11 }, { 2, -1, 3 } }, [6] = { { -2, -1, 13 }, { 2, 1, 5 } } },
  curve_a = { [0] = { { 0, 2, 8 }, { -1, -3, 15 } }, [2] = { { 0, 2, 8 }, { 1, -3, 1 } },
    [4] = { { -2, 0, 12 }, { 3, -1, 3 } }, [6] = { { -2, 0, 12 }, { 3, 1, 5 } },
    [8] = { { 0, -2, 0 }, { 1, 3, 7 } }, [10] = { { 0, -2, 0 }, { -1, 3, 9 } },
    [12] = { { 2, 0, 4 }, { -3, 1, 11 } }, [14] = { { 2, 0, 4 }, { -3, -1, 13 } } },
  curve_b = { [0] = { { 1, 2, 7 }, { -2, -2, 14 } }, [2] = { { -1, 2, 9 }, { 2, -2, 2 } },
    [4] = { { -2, 1, 11 }, { 2, -2, 2 } }, [6] = { { -2, -1, 13 }, { 2, 2, 6 } },
    [8] = { { -1, -2, 15 }, { 2, 2, 6 } }, [10] = { { 1, -2, 1 }, { -2, 2, 10 } },
    [12] = { { 2, -1, 3 }, { -2, 2, 10 } }, [14] = { { 2, 1, 5 }, { -2, -2, 14 } } },
}

-- The two ends of a piece standing at pos: {{position, direction}, ...};
-- nil for a ramp or an unknown piece.
function M.ends(proto, pos, direction)
  local kind = M.kind(proto)
  local d = kind and M.normal_direction(kind, direction)
  local rows = kind and ENDS[kind] and ENDS[kind][d]
  if not rows then return nil end
  local out = {}
  for i, row in ipairs(rows) do
    out[i] = { position = { x = pos.x + row[1], y = pos.y + row[2] }, direction = row[3] }
  end
  return out
end

-- Parity of an end point by the direction a train leaves through it.
local END_PARITY = {}
for d = 0, 15 do
  if d == 0 or d == 8 or d == 3 or d == 5 or d == 11 or d == 13 then END_PARITY[d] = { 1, 0 }
  elseif d == 4 or d == 12 or d == 1 or d == 7 or d == 9 or d == 15 then END_PARITY[d] = { 0, 1 }
  else END_PARITY[d] = { 1, 1 } end
end
M.END_PARITY = END_PARITY

-- The rail end point nearest pos for a heading (ties upward).
function M.snap_end(pos, heading)
  local p = END_PARITY[heading % 16]
  return { x = to_parity(pos.x, p[1]), y = to_parity(pos.y, p[2]) }
end

-- From an end leaving in direction D, the piece each connection direction
-- names: {name, direction, dx, dy (its centre from the end point), ex, ey
-- (its far end from the end point), ed (the direction leaving that end)}.
local EXTEND = {
  [0] = { straight = { "straight-rail", 0, 0, -1, 0, -2, 0 }, left = { "curved-rail-a", 0, 0, -2, -1, -5, 15 }, right = { "curved-rail-a", 2, 0, -2, 1, -5, 1 } },
  [1] = { straight = { "half-diagonal-rail", 2, 1, -2, 2, -4, 1 }, left = { "curved-rail-a", 10, 1, -3, 1, -5, 0 }, right = { "curved-rail-b", 2, 1, -2, 3, -4, 2 } },
  [2] = { straight = { "straight-rail", 2, 1, -1, 2, -2, 2 }, left = { "curved-rail-b", 10, 2, -2, 3, -4, 1 }, right = { "curved-rail-b", 12, 2, -2, 4, -3, 3 } },
  [3] = { straight = { "half-diagonal-rail", 4, 2, -1, 4, -2, 3 }, left = { "curved-rail-b", 4, 2, -1, 4, -3, 2 }, right = { "curved-rail-a", 12, 3, -1, 5, -1, 4 } },
  [4] = { straight = { "straight-rail", 4, 1, 0, 2, 0, 4 }, left = { "curved-rail-a", 4, 2, 0, 5, -1, 3 }, right = { "curved-rail-a", 6, 2, 0, 5, 1, 5 } },
  [5] = { straight = { "half-diagonal-rail", 6, 2, 1, 4, 2, 5 }, left = { "curved-rail-a", 14, 3, 1, 5, 1, 4 }, right = { "curved-rail-b", 6, 2, 1, 4, 3, 6 } },
  [6] = { straight = { "straight-rail", 6, 1, 1, 2, 2, 6 }, left = { "curved-rail-b", 14, 2, 2, 4, 3, 5 }, right = { "curved-rail-b", 0, 2, 2, 3, 4, 7 } },
  [7] = { straight = { "half-diagonal-rail", 0, 1, 2, 2, 4, 7 }, left = { "curved-rail-b", 8, 1, 2, 3, 4, 6 }, right = { "curved-rail-a", 0, 1, 3, 1, 5, 8 } },
  [8] = { straight = { "straight-rail", 0, 0, 1, 0, 2, 8 }, left = { "curved-rail-a", 8, 0, 2, 1, 5, 7 }, right = { "curved-rail-a", 10, 0, 2, -1, 5, 9 } },
  [9] = { straight = { "half-diagonal-rail", 2, -1, 2, -2, 4, 9 }, left = { "curved-rail-a", 2, -1, 3, -1, 5, 8 }, right = { "curved-rail-b", 10, -1, 2, -3, 4, 10 } },
  [10] = { straight = { "straight-rail", 2, -1, 1, -2, 2, 10 }, left = { "curved-rail-b", 2, -2, 2, -3, 4, 9 }, right = { "curved-rail-b", 4, -2, 2, -4, 3, 11 } },
  [11] = { straight = { "half-diagonal-rail", 4, -2, 1, -4, 2, 11 }, left = { "curved-rail-b", 12, -2, 1, -4, 3, 10 }, right = { "curved-rail-a", 4, -3, 1, -5, 1, 12 } },
  [12] = { straight = { "straight-rail", 4, -1, 0, -2, 0, 12 }, left = { "curved-rail-a", 12, -2, 0, -5, 1, 11 }, right = { "curved-rail-a", 14, -2, 0, -5, -1, 13 } },
  [13] = { straight = { "half-diagonal-rail", 6, -2, -1, -4, -2, 13 }, left = { "curved-rail-a", 6, -3, -1, -5, -1, 12 }, right = { "curved-rail-b", 14, -2, -1, -4, -3, 14 } },
  [14] = { straight = { "straight-rail", 6, -1, -1, -2, -2, 14 }, left = { "curved-rail-b", 6, -2, -2, -4, -3, 13 }, right = { "curved-rail-b", 8, -2, -2, -3, -4, 15 } },
  [15] = { straight = { "half-diagonal-rail", 0, -1, -2, -2, -4, 15 }, left = { "curved-rail-b", 0, -1, -2, -3, -4, 14 }, right = { "curved-rail-a", 8, -1, -3, -1, -5, 0 } },
}
M.EXTEND = EXTEND
-- Rails each piece takes (its items_to_place_this count in 2.0.77).
M.RAIL_COST = { ["straight-rail"] = 1, ["half-diagonal-rail"] = 2, ["curved-rail-a"] = 3, ["curved-rail-b"] = 3 }

-- The tiles a piece's track crosses, approximately: every tile within one
-- tile of the line from one end through the centre to the other (rails are
-- two tiles wide). Sorted {x, y} tile corners.
function M.tiles(proto, pos, direction)
  local ends = M.ends(proto, pos, direction)
  if not ends then return nil end
  local seen, out = {}, {}
  local function mark(x, y)
    for tx = math.floor(x - 0.99), math.floor(x + 0.99) do
      for ty = math.floor(y - 0.99), math.floor(y + 0.99) do
        local cx, cy = tx + 0.5, ty + 0.5
        if (cx - x) ^ 2 + (cy - y) ^ 2 <= 1.0 + 1e-9 then
          local key = tx .. "," .. ty
          if not seen[key] then seen[key] = true; out[#out + 1] = { x = tx, y = ty } end
        end
      end
    end
  end
  local a, b = ends[1].position, ends[2].position
  for _, leg in ipairs({ { a, pos }, { pos, b } }) do
    local from, to = leg[1], leg[2]
    local steps = math.max(1, math.ceil(math.max(math.abs(to.x - from.x), math.abs(to.y - from.y)) * 4))
    for i = 0, steps do
      mark(from.x + (to.x - from.x) * i / steps, from.y + (to.y - from.y) * i / steps)
    end
  end
  table.sort(out, function(p, q) if p.y ~= q.y then return p.y < q.y end return p.x < q.x end)
  return out
end

-- ------------------------------------------------------------------ routes

M.MAX_ROUTE_PIECES = 400
M.MAX_SEGMENTS = 32

local function piece_row(entry, at)
  local name, d = entry[1], entry[2]
  return { name = name, position = { x = at.x + entry[3], y = at.y + entry[4] }, direction = d,
    rails = M.RAIL_COST[name] }
end

-- Validates one segment; returns an error text or nil.
local function segment_issue(seg, i)
  if type(seg) ~= "table" then return string.format("segments[%d] must be an object", i - 1) end
  local kinds = 0
  if seg.straight ~= nil then kinds = kinds + 1 end
  if seg.to ~= nil then kinds = kinds + 1 end
  if seg.turn ~= nil then kinds = kinds + 1 end
  if kinds ~= 1 then return string.format("segments[%d] takes exactly one of straight, to or turn", i - 1) end
  if seg.straight ~= nil and (type(seg.straight) ~= "number" or seg.straight % 1 ~= 0 or seg.straight < 1) then
    return string.format("segments[%d].straight is a count of pieces, 1 or more", i - 1)
  end
  if seg.to ~= nil and not (type(seg.to) == "table" and type(seg.to.x) == "number" and type(seg.to.y) == "number") then
    return string.format("segments[%d].to must be {x, y}", i - 1)
  end
  if seg.turn ~= nil then
    if seg.turn ~= "left" and seg.turn ~= "right" then return string.format('segments[%d].turn is "left" or "right"', i - 1) end
    local deg = seg.degrees == nil and 90 or seg.degrees
    if type(deg) ~= "number" or deg <= 0 or deg > 180 or math.abs(deg / 22.5 - math.floor(deg / 22.5 + 0.5)) > 1e-6 then
      return string.format("segments[%d].degrees is a multiple of 22.5 up to 180 (45 and 90 are the usual turns)", i - 1)
    end
  end
end

-- How many straight pieces from end point p heading d reach `to`, or nil
-- and why: `to` must lie on the line ahead.
local function pieces_to(p, d, to)
  local step = EXTEND[d].straight
  local sx, sy = step[5], step[6]
  local rx, ry = to.x - p.x, to.y - p.y
  -- along: how far ahead in steps; across: off the line.
  local len2 = sx * sx + sy * sy
  local along = (rx * sx + ry * sy) / len2
  local cx, cy = rx - along * sx, ry - along * sy
  local across = math.sqrt(cx * cx + cy * cy)
  if across > 1.01 then
    return nil, string.format("(%g, %g) is %.1f tiles off the line heading %d from (%g, %g)", to.x, to.y, across, d, p.x, p.y)
  end
  if along < -0.01 then
    return nil, string.format("(%g, %g) lies behind the end (%g, %g) heading %d", to.x, to.y, p.x, p.y, d)
  end
  return math.floor(along + 0.5)
end

-- Lays a route: start {x, y} (snapped to an end point for the heading),
-- heading 0-15 (the way the track runs from start), segments in order:
-- {straight = n} n straight pieces; {to = {x, y}} straight pieces up to that
-- point on the line ahead; {turn = "left"|"right", degrees = 90} curves.
-- Returns {start, heading, pieces = [{name, position, direction, rails}],
-- end = {position, direction}, rails (total items), segments = [{from,
-- to, pieces}]} or nil, error text.
function M.route(start, heading, segments)
  if not (type(start) == "table" and type(start.x) == "number" and type(start.y) == "number") then
    return nil, "a route needs start = {x, y}"
  end
  if type(heading) ~= "number" or heading % 1 ~= 0 or heading < 0 or heading > 15 then
    return nil, "a route needs direction 0-15: the way the track leaves start (0 north, 4 east)"
  end
  if type(segments) ~= "table" or #segments == 0 or #segments > M.MAX_SEGMENTS then
    return nil, string.format("a route needs 1-%d segments", M.MAX_SEGMENTS)
  end
  for i, seg in ipairs(segments) do
    local issue = segment_issue(seg, i)
    if issue then return nil, issue end
  end
  local p = M.snap_end(start, heading)
  local d = heading
  local pieces, legs, rails = {}, {}, 0
  local function add(entry)
    if #pieces >= M.MAX_ROUTE_PIECES then return false end
    local row = piece_row(entry, p)
    pieces[#pieces + 1] = row
    rails = rails + (row.rails or 0)
    p = { x = p.x + entry[5], y = p.y + entry[6] }
    d = entry[7]
    return true
  end
  for i, seg in ipairs(segments) do
    local from = { position = { x = p.x, y = p.y }, direction = d }
    local first = #pieces + 1
    local n, turn = 0, nil
    if seg.straight then n = seg.straight end
    if seg.to then
      local count, why = pieces_to(p, d, seg.to)
      if not count then return nil, string.format("segments[%d]: %s", i - 1, why) end
      n = count
    end
    for _ = 1, n do
      if not add(EXTEND[d].straight) then
        return nil, string.format("a route is at most %d pieces", M.MAX_ROUTE_PIECES)
      end
    end
    if seg.turn then
      turn = math.floor((seg.degrees or 90) / 22.5 + 0.5)
      for _ = 1, turn do
        if not add(EXTEND[d][seg.turn]) then
          return nil, string.format("a route is at most %d pieces", M.MAX_ROUTE_PIECES)
        end
      end
    end
    legs[i] = { from = from, to = { position = { x = p.x, y = p.y }, direction = d },
      pieces = #pieces - first + 1 }
  end
  return { start = M.snap_end(start, heading), heading = heading, pieces = pieces,
    ["end"] = { position = p, direction = d }, rails = rails, segments = legs }
end

-- rail_route {start, direction, segments} or {routes = [{start, direction,
-- segments}]} (at most 8): each route's pieces in order with the rails
-- they take, its end (to chain the next route from) and each segment's
-- ends. Pure arithmetic: nothing in the world is read.
M.MAX_RPC_ROUTES = 8
function M.route_rpc(params)
  if type(params) ~= "table" then error("rail_route needs start, direction and segments", 0) end
  local list = params.routes
  if list == nil then list = { { start = params.start, direction = params.direction, segments = params.segments } } end
  if type(list) ~= "table" or #list == 0 or #list > M.MAX_RPC_ROUTES then
    error(string.format("rail_route takes 1-%d routes", M.MAX_RPC_ROUTES), 0)
  end
  local out, rails_total, pieces_total = {}, 0, 0
  for i, r in ipairs(list) do
    local route, why = M.route(type(r) == "table" and r.start, type(r) == "table" and r.direction, type(r) == "table" and r.segments)
    if not route then error(string.format("RAIL_ROUTE: routes[%d]: %s", i - 1, why), 0) end
    local x1, y1, x2, y2
    for _, piece in ipairs(route.pieces) do
      for _, e in ipairs(M.ends(piece.name, piece.position, piece.direction) or {}) do
        x1, y1 = math.min(x1 or e.position.x, e.position.x), math.min(y1 or e.position.y, e.position.y)
        x2, y2 = math.max(x2 or e.position.x, e.position.x), math.max(y2 or e.position.y, e.position.y)
      end
    end
    route.area = x1 and { left_top = { x = x1 - 1, y = y1 - 1 }, right_bottom = { x = x2 + 1, y = y2 + 1 } } or nil
    out[i] = route
    rails_total, pieces_total = rails_total + route.rails, pieces_total + #route.pieces
  end
  return { routes = out, rails = rails_total, pieces = pieces_total }
end

-- --------------------------------------------------------- live rail ends

-- The ends of a standing rail entity as the game gives them:
-- {front = {position, direction}, back = ...}; nil when unreadable.
function M.live_ends(e)
  local out
  for name, which in pairs({ front = defines.rail_direction.front, back = defines.rail_direction.back }) do
    local rail_end = read(function() return e.get_rail_end(which) end)
    local location = rail_end and read(function() return rail_end.location end)
    if location then
      out = out or {}
      out[name] = { position = { x = location.position.x, y = location.position.y }, direction = location.direction }
    end
  end
  return out
end

-- ------------------------------------------------------------- catalog

-- The grid rules describe_prototype gives a rail piece, a train stop, a
-- signal or rolling stock: nil for anything else.
function M.describe(proto)
  local kind = M.kind(proto)
  local t = type_of(proto)
  if kind and kind ~= "legacy" then
    local dirs, parity = {}, {}
    for d = 0, 14, 2 do
      local kept = M.normal_direction(kind, d)
      if kept == d then dirs[#dirs + 1] = d end
    end
    for _, d in ipairs(dirs) do
      local p = centre_parity(kind, d)
      if p then parity[#parity + 1] = { direction = d, x = p[1] == 1 and "odd" or "even", y = p[2] == 1 and "odd" or "even" } end
    end
    local out = { grid = 2, piece = kind, directions = dirs, centre = parity,
      note = "The game snaps the centre to the parity shown (nearest such value, ties upward); "
        .. (HALF_TURN_SAME[kind] and "direction d and d + 8 are the same piece. " or "")
        .. "Plan track with rail route or build layout rails, which chain pieces end to end." }
    local ends = {}
    for _, d in ipairs(dirs) do
      local rows = ENDS[kind] and ENDS[kind][d]
      if rows then
        ends[#ends + 1] = { direction = d, ends = { { dx = rows[1][1], dy = rows[1][2], leaves = rows[1][3] },
          { dx = rows[2][1], dy = rows[2][2], leaves = rows[2][3] } } }
      end
    end
    if #ends > 0 then out.ends = ends end
    return out
  end
  if t == "train-stop" then
    return { grid = 2, centre = { { x = "odd", y = "odd" } }, directions = { 0, 4, 8, 12 },
      note = "A stop serves trains moving the way it faces and stands on their right: beside a north-south track "
        .. "at x, a stop facing north (0) goes at x + 2, one facing south (8) at x - 2. The leading locomotive "
        .. "stops with its centre 3 tiles short of the stop's position." }
  end
  if SIGNALS[t or ""] then
    return { directions = { 0, 2, 4, 6, 8, 10, 12, 14 },
      note = "A signal stands on the right of the trains it governs and faces them: direction d governs trains "
        .. "moving (d + 8) % 16. A lone signal makes its track one-way; pair it with one on the other side for "
        .. "two-way track." }
  end
  if ROLLING[t or ""] then
    return { directions = { 0, 2, 4, 6, 8, 10, 12, 14 },
      note = "Rolling stock stands on a rail, its centre on the track line; direction picks which of the rail's two "
        .. "headings it faces (the nearer one, ties clockwise). Placed within reach of another car on the same "
        .. "track it couples: centres 7 tiles apart (joint 4 + connection 3). An inserter beside a wagon reaches it "
        .. "from the 6 tiles along each side, from 3 tiles before its centre to 3 after." }
  end
end

return M
