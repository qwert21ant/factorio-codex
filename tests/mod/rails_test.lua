-- rails.lua: the 2.0 rail grid, piece ends and routes. The expected values
-- are what a native 2.0.77 game did (pieces created on a lab surface and
-- read back), so the arithmetic agrees with the game.
local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path

local failures = 0
local function check(cond, what)
  if cond then print("ok   " .. what) else failures = failures + 1; print("FAIL " .. what) end
end

local function proto(name, kind, items)
  return { name = name, type = kind or name, items_to_place_this = items or { { name = "rail", count = 1 } } }
end
local rail_item = { name = "rail", place_result = proto("straight-rail") }
_G.prototypes = {
  item = { rail = rail_item, ["train-stop"] = { name = "train-stop", place_result = proto("train-stop", "train-stop",
    { { name = "train-stop", count = 1 } }) } },
  entity = { ["curved-rail-a"] = proto("curved-rail-a", nil, { { name = "rail", count = 3 } }),
    ["curved-rail-b"] = proto("curved-rail-b", nil, { { name = "rail", count = 3 } }),
    ["half-diagonal-rail"] = proto("half-diagonal-rail", nil, { { name = "rail", count = 2 } }),
    ["straight-rail"] = rail_item.place_result },
}
_G.defines = { rail_direction = { front = 0, back = 1 } }

local rails = require("scripts.rails")

-- Snapping: what the game built when asked (2.0.77).
local cases = {
  { "straight-rail", 0, 0, 0, 1, 1 }, { "straight-rail", 0, 2, 2, 3, 3 }, { "straight-rail", 0, 0.5, 0.5, 1, 1 },
  { "straight-rail", 4, 3, 2, 3, 3 }, { "straight-rail", 2, 1, 0, 2, 0 }, { "straight-rail", 2, 3, 2, 4, 2 },
  { "straight-rail", 6, 0.5, 0.5, 0, 0 }, { "straight-rail", 0, -30, -221, -29, -221 },
  { "straight-rail", 0, -30, -220, -29, -219 },
  { "half-diagonal-rail", 2, 0, 0, 1, 1 }, { "half-diagonal-rail", 6, 3, 2, 3, 3 },
  { "curved-rail-a", 0, 1, 1, 1, 2 }, { "curved-rail-a", 0, 0.5, 0.5, 1, 0 }, { "curved-rail-a", 4, 1, 0, 2, 1 },
  { "curved-rail-a", 12, 3, 2, 4, 3 }, { "curved-rail-a", 10, 0, 1, 1, 2 },
  { "curved-rail-b", 0, 0, 0, 1, 1 }, { "curved-rail-b", 14, 2, 2, 3, 3 },
}
local all = true
for _, c in ipairs(cases) do
  local got = rails.snap(proto(c[1]), { x = c[3], y = c[4] }, c[2])
  if not (got and got.x == c[5] and got.y == c[6]) then
    all = false
    print(string.format("  %s dir %d at (%g, %g): got (%s, %s), game (%g, %g)", c[1], c[2], c[3], c[4],
      got and got.x, got and got.y, c[5], c[6]))
  end
end
check(all, "rail pieces snap where the 2.0.77 game put them (parity by piece and direction, ties upward)")
local stop = rails.snap(proto("train-stop", "train-stop"), { x = -150, y = 3 }, 4)
check(stop.x == -149 and stop.y == 3, "a train stop snaps to odd x and y")
check(rails.snap(proto("inserter", "inserter"), { x = 0.5, y = 0.5 }, 0) == nil, "other entities are not on the rail grid")

-- Directions: 8-way, straight and half-diagonal pieces fold d + 8.
check(rails.normal_direction("straight", 12) == 4 and rails.normal_direction("half", 10) == 2,
  "a straight or half-diagonal piece reads direction % 8 back")
check(rails.normal_direction("curve_a", 12) == 12, "curved pieces keep all 8 directions")
check(rails.normal_direction("ramp", 6) == 4 and rails.normal_direction("ramp", 10) == 8, "a rail ramp faces 4 ways")
local ramp = rails.snap({ name = "rail-ramp", type = "rail-ramp" }, { x = 30, y = -20 }, 6)
check(ramp.x == 30 and ramp.y == -19, "a ramp snaps like curve A (2.0.77: direction 6 at (30, -20) stood at (30, -19))")
local elevated = rails.snap({ name = "elevated-curved-rail-a", type = "elevated-curved-rail-a" }, { x = 30, y = -20 }, 4)
check(elevated.x == 30 and elevated.y == -19, "elevated pieces snap as their ground pieces")
local d, note = rails.normal_direction("curve_b", 5)
check(d == 4 and note ~= nil, "an odd direction is none of a rail's and is noted")

-- The item and count each piece takes.
local item, entity, count = rails.resolve("curved-rail-a")
check(item == "rail" and entity.name == "curved-rail-a" and count == 3, "curved-rail-a is placed by 3 rails")
item, entity, count = rails.resolve("rail")
check(item == "rail" and entity.name == "straight-rail" and count == 1, "the rail item places one straight rail")
item, entity, count = rails.resolve("half-diagonal-rail")
check(item == "rail" and entity.name == "half-diagonal-rail" and count == 2, "a half-diagonal piece takes 2 rails")
check(rails.resolve("no-such-thing") == nil, "an unknown name resolves to nothing")

-- Every extension the table names joins the end it extends (its near end
-- is the end point facing back) and leaves where the table says.
local joined = true
for D = 0, 15 do
  local o = rails.snap_end({ x = 100, y = 100 }, D)
  for _, way in ipairs({ "straight", "left", "right" }) do
    local e = rails.EXTEND[D][way]
    local piece_ends = rails.ends(proto(e[1]), { x = o.x + e[3], y = o.y + e[4] }, e[2])
    local near, far = false, false
    for _, pe in ipairs(piece_ends or {}) do
      if pe.position.x == o.x and pe.position.y == o.y and pe.direction == (D + 8) % 16 then near = true end
      if pe.position.x == o.x + e[5] and pe.position.y == o.y + e[6] and pe.direction == e[7] then far = true end
    end
    if not (near and far) then joined = false; print(string.format("  end %d %s: %s", D, way, e[1])) end
    -- The piece's centre parity is the grid's, and so is its far end's.
    local at = { x = o.x + e[3], y = o.y + e[4] }
    local far_at = rails.snap_end({ x = o.x + e[5], y = o.y + e[6] }, e[7])
    if far_at.x ~= o.x + e[5] or far_at.y ~= o.y + e[6] then joined = false; print(string.format("  end %d %s far end off grid", D, way)) end
    local snapped = rails.snap(proto(e[1]), at, e[2])
    if snapped.x ~= at.x or snapped.y ~= at.y then joined = false; print(string.format("  end %d %s off grid", D, way)) end
  end
end
check(joined, "each of the 48 extensions joins its end and lies on the rail grid")

-- Routes.
local r = rails.route({ x = 0, y = 0 }, 0, { { turn = "left", degrees = 90 } })
check(#r.pieces == 4 and r.rails == 12, "a 90 degree turn is four curves and 12 rails")
check(r.start.x == 1 and r.start.y == 0, "the start snaps to an end point for the heading (odd x, even y heading north)")
check(r["end"].position.x - r.start.x == -13 and r["end"].position.y - r.start.y == -13 and r["end"].direction == 12,
  "turning left from north moves the end 13 along and 13 across, heading west")
r = rails.route({ x = 0, y = 0 }, 0, { { turn = "right", degrees = 45 } })
check(#r.pieces == 2 and r.rails == 6 and r["end"].position.x - r.start.x == 4 and r["end"].position.y - r.start.y == -9
  and r["end"].direction == 2, "a 45 degree right turn is two curves, 6 rails, 9 along and 4 across")
r = rails.route({ x = 0, y = 1 }, 4, { { turn = "left", degrees = 180 } })
check(#r.pieces == 8 and r["end"].position.y - r.start.y == -26 and r["end"].position.x == r.start.x and r["end"].direction == 12,
  "a U-turn is eight curves and puts the return track 26 tiles across")
r = rails.route({ x = 0, y = 1 }, 4, { { straight = 3 }, { to = { x = 20, y = 1 } } })
check(#r.pieces == 10 and r["end"].position.x == 20 and r.rails == 10, "straight pieces run on to a point ahead")
local chain = true
local p, dir = r.start, 4
for _, piece in ipairs(r.pieces) do
  local ends = rails.ends(proto(piece.name), piece.position, piece.direction)
  local ok, far = false, nil
  for _, e in ipairs(ends) do
    if e.position.x == p.x and e.position.y == p.y and e.direction == (dir + 8) % 16 then ok = true else far = e end
  end
  if far then p, dir = far.position, far.direction end
  chain = chain and ok
end
check(chain, "a route's pieces join end to end")
local bad, why = rails.route({ x = 0, y = 1 }, 4, { { to = { x = 20, y = 7 } } })
check(bad == nil and why:find("off the line"), "a point off the line ahead is refused")
bad, why = rails.route({ x = 0, y = 1 }, 4, { { turn = "left", degrees = 30 } })
check(bad == nil and why:find("22.5"), "turns are multiples of 22.5 degrees")
bad, why = rails.route({ x = 0, y = 1 }, 4, { { straight = 401 } })
check(bad == nil and why:find("400"), "a route is at most 400 pieces")

-- rail_route: routes, bills and areas.
local out = rails.route_rpc({ routes = { { start = { x = 0, y = 1 }, direction = 4, segments = { { straight = 2 } } },
  { start = { x = 10, y = 1 }, direction = 4, segments = { { turn = "right" } } } } })
check(#out.routes == 2 and out.rails == 14 and out.pieces == 6 and out.routes[1].area ~= nil, "rail_route totals its routes")

-- Tiles: a straight piece crosses its 2 x 2 cell; a curve a band along it.
local tiles = rails.tiles(proto("straight-rail"), { x = 1, y = 1 }, 0)
local set = {}
for _, t in ipairs(tiles) do set[t.x .. "," .. t.y] = true end
check(set["0,0"] and set["1,1"] and set["0,1"] and set["1,0"], "a straight rail covers its 2 x 2 cell")

-- Catalog.
local desc = rails.describe(proto("curved-rail-a"))
check(desc.grid == 2 and #desc.directions == 8 and desc.centre[1].x == "odd" and desc.centre[1].y == "even",
  "describe gives a curve its 8 directions and centre parity")
desc = rails.describe(proto("straight-rail"))
check(#desc.directions == 4, "describe gives a straight rail its 4 distinct directions")
check(rails.describe(proto("rail-signal", "rail-signal")).note:find("right"), "describe says which side a signal stands on")

if failures > 0 then print(failures .. " FAILED"); os.exit(1) end
print("ALL RAILS TESTS PASSED")
