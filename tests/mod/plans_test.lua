local here = (arg and arg[0] or "."):match("^(.*)/[^/]+$") or "."
package.path = here .. "/../../mod/agentic-companion/?.lua;" .. package.path
local failures = 0
local function check(ok, name) print((ok and "ok   " or "FAIL ") .. name); if not ok then failures = failures + 1 end end
local inventory_count = 2
-- The body's surface for the tags (nil: no tags) is set by the surface tests.
local anchor_ref
local body = { valid = true, position = { x = 0, y = 0 }, walking_state = {}, mining_state = {}, crafting_queue = {}, crafting_queue_size = 0 }
body.get_main_inventory = function() return { get_contents = function() return { { name = "iron-plate", count = inventory_count } } end } end
body.cancel_crafting = function(args) table.remove(body.crafting_queue, args.index); body.crafting_queue_size = #body.crafting_queue end
package.loaded["scripts.companion"] = { require_companion = function() return body end,
  -- Any body state but absent (remote actions, reads, queue_plan); no surface tag.
  require_present = function() return { state = "on_surface", force = body.force, surface = body.surface } end,
  anchor = function() return anchor_ref and { surface_ref = anchor_ref, state = "on_surface" } or nil end,
  get = function() return body end }
local starts = {}
local queued_place_output_target
local walk_arrival
local function runner(kind) return { start = function(task) starts[#starts + 1] = kind; if kind == "place" then queued_place_output_target = task.output_target end; if kind == "walk_to" then walk_arrival = { mode = task.arrival_mode, radius = task.arrival_radius } end end, tick = function(task) local fails = kind == "mine" and task.target and task.target.x == 1; if kind == "mine" and not fails then inventory_count = 5 end; return { status = fails and "failed" or "done", detail = fails and "physical failure" or kind .. " done" } end } end
local walk, mine, craft = runner("walk_to"), runner("mine"), runner("craft")
package.loaded["scripts.actions.walk"], package.loaded["scripts.actions.mine"], package.loaded["scripts.actions.pickup"], package.loaded["scripts.actions.craft"] = walk, mine, runner("pickup"), craft
-- footprint_exit's geometry is build_plan_recovery_test's; here it records
-- what the plan recovery asks and answers a spot 3.5 tiles north.
local exit_asked
package.loaded["scripts.actions.build"] = { place = runner("place"), rotate = runner("rotate"),
  set_recipe_action = { runner = runner("set_recipe"), make_task = function() return {} end },
  footprint_exit = function(_, proto, position, direction)
    exit_asked = { proto = proto, position = position, direction = direction }
    return { x = position.x, y = position.y - 3.5 }
  end }
package.loaded["scripts.actions.transfer"] = { insert = runner("insert"), extract = runner("extract"),
  flush_action = { runner = runner("flush_fluid"), make_task = function() return {} end } }
package.loaded["scripts.actions.build_plan"] = runner("build_plan")
local inspected = 0
package.loaded["scripts.inspect"] = { MAX_TARGETS = 64, inspect = function(params)
  inspected = inspected + 1
  -- As an uncharted or foreign target beyond 30 tiles: the read is refused.
  local t = params.targets[1]
  if (body.position.x - t.x) ^ 2 + (body.position.y - t.y) ^ 2 > 900 then
    return { entities = { { error = "inspect positions must be within 30 tiles of Codex, or on an own-force entity in a charted chunk" } } }
  end
  return { entities = { { inventories = { output = { ["iron-plate"] = inspected >= 2 and 1 or 0 } } } } }
end }
_G.game, _G.defines = { tick = 0 }, { shooting = { not_shooting = 0 } }
_G.storage = { tasks = { next_id = 1, records = {}, queue = {}, active = nil } }
local tasks = require("scripts.tasks")
tasks.set_observer(function(params) return { tick = game.tick, detail = params.detail, entities = {}, resource_patches = {}, character = { inventory = { ["iron-plate"] = 5 } } } end)
local old_count_ok = pcall(tasks.queue_plan, { steps = { { action = "craft_items", recipe = "gear", count = 1 } } })
local missing_crafts_ok = pcall(tasks.queue_plan, { steps = { { action = "craft_items", recipe = "gear" } } })
local fractional_crafts_ok = pcall(tasks.queue_plan, { steps = { { action = "craft_items", recipe = "gear", crafts = 1.5 } } })
check(not old_count_ok and not missing_crafts_ok and not fractional_crafts_ok,
  "direct queue_plan rejects old count and requires integer crafts from 1 to 100")
check(not pcall(tasks.queue_plan, { steps = { { action = "walk_to", x = 1, y = 2 } }, observation_detail = "brief" }),
  "direct queue_plan accepts only none, compact, or full terminal observation detail")
check(not pcall(tasks.queue_plan, { steps = { { action = "wait_for_research", technology = "x", timeout_seconds = 1.5 } } }),
  "parked research steps enforce their bounded DTOs in Lua")
local removed_ok, removed_error = pcall(tasks.queue_plan, { steps = { { action = "validate_factory_component",
  source_tick = 0, positions = { { x = 0, y = 0 } }, duration_seconds = 1 } } })
check(not removed_ok and tostring(removed_error):match("unknown plan action") ~= nil,
  "the removed validate_factory_component action is no longer accepted")
local role_ok, role_error = pcall(tasks.queue_plan, { steps = { { action = "extract_items", x = 1, y = 1,
  inventory = "furnace_source" } } })
check(not role_ok and tostring(role_error):match("inventory must be one of main, input, output") ~= nil
  and not pcall(tasks.queue_plan, { steps = { { action = "insert_items", x = 1, y = 1, items = { coal = 1 }, inventory = "cargo" } } }),
  "insert and extract inventory roles are checked at queue time")
check(not pcall(tasks.queue_plan, { steps = { { action = "configure_entity", x = 1, y = 1 } } })
  and not pcall(tasks.queue_plan, { steps = { { action = "place_tiles", item = "landfill" } } })
  and not pcall(tasks.queue_plan, { steps = { { action = "equip" } } })
  and not pcall(tasks.queue_plan, { steps = { { action = "set_requests", target = { x = 1, y = 1 }, requests = {} } } }),
  "the stage A actions are plan actions whose steps are validated at queue time")
local first = tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 2,
  arrival_mode = "within_radius", arrival_radius = 2 }, { action = "mine", x = 3, y = 4, count = 1 } }, observation_detail = "compact" })
local successor = tasks.queue_plan({ steps = { { action = "craft_items", recipe = "gear", crafts = 1, wait_for_completion = false } }, after_plan_id = first.plan_id })
check(first.plan_id == 1 and successor.plan_id == 2, "queue_plan returns IDs immediately in the flat FIFO")
for tick = 1, 5 do game.tick = tick; tasks.on_tick() end
local a, b = tasks.plan_status({ plan_id = 1 }), tasks.plan_status({ plan_id = 2 })
check(a.status == "completed" and a.completed_steps == 2, "Lua plan executes all steps contiguously")
check(walk_arrival.mode == "within_radius" and walk_arrival.radius == 2,
  "queued walk forwards its explicit arrival contract to the physical runner")
check(a.inventory_delta and a.inventory_delta["iron-plate"] == 3,
  "terminal plan exposes inventory delta independently of its observation")
check(a.execution.mode == "sequential_nontransactional" and a.execution.rollback == "none"
  and #a.execution.committed_steps == 2 and a.execution.committed_steps[1] == 1
  and a.execution.committed_steps[2] == 2 and a.execution.incomplete_step == nil,
  "terminal plan declares its committed sequential nontransactional effects")
check(b.status == "completed" and table.concat(starts, ",") == "walk_to,mine,craft", "successful predecessor releases successor without interleaving")
check(a.transitions[1].status == "queued" and a.transitions[2].status == "running"
  and a.transitions[3].status == "completed" and #a.transitions == 3
  and a.transitions[1].tick == 0 and a.transitions[2].tick == 1 and a.transitions[3].tick == 2
  and b.transitions[1].status == "queued" and b.transitions[2].status == "running"
  and b.transitions[3].status == "completed" and #b.transitions == 3
  and b.transitions[1].tick == 0 and b.transitions[2].tick == 3 and b.transitions[3].tick == 3
  and b.after_plan_id == first.plan_id,
  "terminal plan status retains exact game-tick queued-through-completed milestones even when first polled late")
local transition_count = #b.transitions
-- The package bridge's compact poll: only plan_id, source, status and its
-- ticks (with the read's tick), no outcomes or observation.
do
  local compact = tasks.plan_status({ plan_id = 1, compact = true })
  local keys = 0
  for _ in pairs(compact) do keys = keys + 1 end
  check(compact.plan_id == 1 and compact.status == "completed" and compact.source == a.source
    and compact.finished_tick == a.finished_tick and compact.source_tick == game.tick and compact.outcomes == nil
    and compact.queued_tick == a.queued_tick and compact.started_tick == a.started_tick and a.started_tick ~= nil
    and a.queued_tick <= a.started_tick and a.started_tick <= a.finished_tick
    and compact.observation == nil and compact.transitions == nil and keys <= 7,
    "a compact plan_status carries only plan_id, source, status, its queued, started and finished ticks and source_tick")
end
tasks.plan_status({ plan_id = 2 }); tasks.plan_status({ plan_id = 2 })
check(#tasks.plan_status({ plan_id = 2 }).transitions == transition_count,
  "plan polling does not fabricate lifecycle transitions")
local pickup_plan = tasks.queue_plan({ steps = { { action = "pickup_items", x = 4, y = 5, item = "iron-ore", count = 3 } } })
game.tick = 5.5; tasks.on_tick()
check(tasks.plan_status({ plan_id = pickup_plan.plan_id }).status == "completed" and starts[#starts] == "pickup",
  "queued plans route pickup_items through the same physical FIFO runner")
check(tasks.plan_status({ plan_id = pickup_plan.plan_id }).observation == nil
  and tasks.plan_status({ plan_id = pickup_plan.plan_id }).inventory_delta ~= nil,
  "terminal observation is opt-in while final inventory deltas remain present")
check(a.observation and a.observation.detail == "compact", "terminal plan includes selected observation")
local bad = tasks.queue_plan({ steps = { { action = "mine", x = 1, y = 1 } } })
local blocked = tasks.queue_plan({ steps = { { action = "walk_to", x = 9, y = 9 } }, after_plan_id = bad.plan_id, observation_detail = "compact" })
check(bad.tick == game.tick and blocked.tick == game.tick, "queue_plan returns the queuing tick that anchors the caller's next_event")
for tick = 6, 9 do game.tick = tick; tasks.on_tick() end
check(tasks.plan_status({ plan_id = bad.plan_id }).status == "failed", "plan failure is observable")
local blocked_status = tasks.plan_status({ plan_id = blocked.plan_id })
check(blocked_status.status == "cancelled"
  and blocked_status.after_plan_id == bad.plan_id
  and blocked_status.transitions[1].status == "queued"
  and blocked_status.transitions[2].status == "cancelled"
  and #blocked_status.transitions == 2
  and blocked_status.observation and blocked_status.observation.tick == blocked_status.transitions[2].tick,
  "failed predecessor preserves its exact ID and queued-to-cancelled successor milestones pre-side-effect")
local waiting = tasks.queue_plan({ steps = { { action = "wait_for_item", x = 2, y = 2, inventory = "output", item = "iron-plate", count = 1 } } })
game.tick = 10; tasks.on_tick(); game.tick = 39; tasks.on_tick(); game.tick = 40; tasks.on_tick()
check(tasks.plan_status({ plan_id = waiting.plan_id }).status == "completed" and inspected == 2, "tick-side wait_for_item uses structured inventory")
local interrupted = tasks.queue_plan({ steps = { { action = "wait_for_item", x = 2, y = 2, inventory = "output", item = "iron-plate", count = 2 } } })
game.tick = 41; tasks.on_tick(); tasks.cancel({ origin = "stop/supervisor", plan_id = interrupted.plan_id })
local interrupted_status = tasks.plan_status({ plan_id = interrupted.plan_id })
check(interrupted_status.status == "cancelled" and interrupted_status.outcomes[1].status == "cancelled",
  "active plan cancellation records the interrupted step")
check(interrupted_status.transitions[1].status == "queued"
  and interrupted_status.transitions[2].status == "running"
  and interrupted_status.transitions[3].status == "waiting"
  and interrupted_status.transitions[4].status == "cancelled"
  and #interrupted_status.transitions == 4
  and interrupted_status.transitions[1].tick == 40
  and interrupted_status.transitions[2].tick == 41
  and interrupted_status.transitions[3].tick == 41
  and interrupted_status.transitions[4].tick == 41,
  "late cancellation status retains only the bounded queued, running, waiting, and final milestones")
inspected = 0
local parked = tasks.queue_plan({ steps = { { action = "wait_for_item", x = 2, y = 2, inventory = "output", item = "iron-plate", count = 99 } } })
local useful = tasks.queue_plan({ steps = { { action = "walk_to", x = 7, y = 7 } } })
local dependent = tasks.queue_plan({ steps = { { action = "walk_to", x = 8, y = 8 } }, after_plan_id = parked.plan_id })
game.tick = 42; tasks.on_tick()
check(tasks.plan_status({ plan_id = parked.plan_id }).status == "waiting",
  "unsatisfied read-only wait parks at the tail of the same FIFO")
game.tick = 43; tasks.on_tick()
check(tasks.plan_status({ plan_id = useful.plan_id }).status == "completed"
  and tasks.plan_status({ plan_id = parked.plan_id }).status == "waiting"
  and tasks.plan_status({ plan_id = dependent.plan_id }).status == "queued",
  "parked read-only wait does not monopolize the physical body while useful work exists")
tasks.cancel({ origin = "stop/supervisor", plan_id = parked.plan_id })
game.tick = 44; tasks.on_tick()
check(tasks.plan_status({ plan_id = dependent.plan_id }).status == "cancelled",
  "dependent successor remains blocked and cancels when its parked predecessor is cancelled")

inspected, body.position = 0, { x = 100, y = 100 }
local remote = tasks.queue_plan({ steps = { { action = "wait_for_item", x = 2, y = 2, inventory = "output", item = "iron-plate", count = 1, timeout_seconds = 2 } } })
game.tick = 45; tasks.on_tick()
local remote_status = tasks.plan_status({ plan_id = remote.plan_id })
check(inspected == 1 and remote_status.status == "failed"
  and remote_status.outcomes[1].error:match("TARGET_OUT_OF_OBSERVATION_RANGE")
  and remote_status.outcomes[1].recovery == nil,
  "an out-of-range wait whose target is not readable from afar fails at once and never walks")
check(remote_status.execution.incomplete_step.step == 1
  and remote_status.execution.incomplete_step.status == "failed"
  and remote_status.execution.incomplete_step.effects == "unknown",
  "failed physical step does not claim rollback or zero side effects")
body.position = { x = 0, y = 0 }
local output_plan = tasks.queue_plan({ steps = { { action = "place_entity", name = "burner-inserter", x = 1, y = 0, output_target = { x = 2, y = 0 } } } })
game.tick = 46; tasks.on_tick()
check(tasks.plan_status({ plan_id = output_plan.plan_id }).status == "completed"
  and queued_place_output_target.x == 2 and queued_place_output_target.y == 0,
  "queued placement carries the expected output identity into the physical task")

inspected = 0
local craft_predecessor = tasks.queue_plan({ steps = {
  { action = "wait_for_item", x = 2, y = 2, inventory = "output", item = "iron-plate", count = 1 },
} })
local craft_successor = tasks.queue_plan({ steps = {
  { action = "walk_to", x = 11, y = 11 },
}, after_plan_id = craft_predecessor.plan_id })
local standalone_craft = tasks.enqueue({ task = {
  type = "craft", recipe = "gear", count = 1, wait_for_completion = false,
} })
game.tick = 139; tasks.on_tick()
game.tick = 140; tasks.on_tick()
check(tasks.get({ task_id = standalone_craft.task_id }).status == "done"
  and tasks.plan_status({ plan_id = craft_predecessor.plan_id }).status == "waiting"
  and craft_successor.after_plan_id == craft_predecessor.plan_id
  and tasks.plan_status({ plan_id = craft_successor.plan_id }).status == "queued"
  and tasks.plan_status({ plan_id = craft_successor.plan_id }).after_plan_id == craft_predecessor.plan_id,
  "standalone legitimate craft preserves the exact successful predecessor ID on its queued successor")
game.tick = 169; tasks.on_tick()
game.tick = 170; tasks.on_tick()
check(tasks.plan_status({ plan_id = craft_predecessor.plan_id }).status == "completed"
  and tasks.plan_status({ plan_id = craft_successor.plan_id }).status == "completed"
  and tasks.plan_status({ plan_id = craft_successor.plan_id }).after_plan_id == craft_predecessor.plan_id,
  "queued successor still releases after its parked predecessor becomes satisfied")

tasks.set_observer(function() error("terminal observation unavailable") end)
local observation_failed = tasks.queue_plan({ steps = { { action = "walk_to", x = 12, y = 12 } }, observation_detail = "compact" })
game.tick = 171; tasks.on_tick()
local observation_failed_status = tasks.plan_status({ plan_id = observation_failed.plan_id })
check(observation_failed_status.status == "failed"
  and observation_failed_status.observation_error:match("terminal observation unavailable")
  and observation_failed_status.transitions[1].status == "queued"
  and observation_failed_status.transitions[2].status == "running"
  and observation_failed_status.transitions[3].status == "failed"
  and #observation_failed_status.transitions == 3
  and observation_failed_status.transitions[1].tick == 170
  and observation_failed_status.transitions[2].tick == 171
  and observation_failed_status.transitions[3].tick == 171,
  "terminal observation failure records one truthful failed milestone without a fabricated completed transition")

local unknown_ok, unknown_error = pcall(tasks.queue_plan, { steps = { { action = "walk_to", x = 1, y = 1 } }, after_plan_id = 9999 })
check(not unknown_ok and tostring(unknown_error):match("PREDECESSOR_UNKNOWN") ~= nil,
  "an unknown or pruned predecessor is refused at enqueue instead of silently cancelling the successor")


-- 0.21: step limit, plan source, activity log.
tasks.set_observer(function(params) return { tick = game.tick } end)
local many = {}
for i = 1, 200 do many[i] = { action = "walk_to", x = i, y = 0 } end
local limit_ok = pcall(tasks.queue_plan, { steps = many })
many[201] = { action = "walk_to", x = 201, y = 0 }
local over_ok, over_error = pcall(tasks.queue_plan, { steps = many })
check(limit_ok and not over_ok and tostring(over_error):match("1%-200 steps") ~= nil,
  "a plan takes up to 200 steps")
tasks.cancel({ origin = "stop/supervisor", all = true })
check(not pcall(tasks.queue_plan, { steps = { { action = "walk_to", x = 1, y = 1 } }, source = "strategist" })
  and not pcall(tasks.queue_plan, { steps = { { action = "walk_to", x = 1, y = 1 } }, source = "package:" }),
  "plan source is pilot, upkeep or package:<id>")
local from_package = tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 } }, source = "package:iron-1" })
local again = tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 } }, source = "package:iron-1" })
check(again.plan_id == from_package.plan_id and again.duplicate == true and #storage.tasks.queue + (storage.tasks.active and 1 or 0) == 1,
  "a package queued again (a retried call whose answer was lost) gets its existing plan, not a second one")
local from_pilot = tasks.queue_plan({ steps = { { action = "walk_to", x = 2, y = 2 } } })
game.tick = 172; tasks.on_tick(); game.tick = 173; tasks.on_tick()
local log = tasks.activity_log({ since_plan_id = from_package.plan_id - 1 })
check(tasks.plan_status({ plan_id = from_package.plan_id }).source == "package:iron-1"
  and log.entries[1].plan_id == from_package.plan_id and log.entries[1].source == "package:iron-1"
  and log.entries[1].status == "completed" and log.entries[1].steps == 1 and log.entries[1].end_tick == 172
  and log.entries[2].plan_id == from_pilot.plan_id and log.entries[2].source == "pilot",
  "activity_log keeps each plan outcome with its source")
check(tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 } }, source = "package:iron-1" }).plan_id
  == from_package.plan_id, "a package that already ran is not queued again")
check(#tasks.activity_log({ limit = 1 }).entries == 1 and tasks.activity_log({ limit = 1 }).omitted > 0
  and not pcall(tasks.activity_log, { limit = 65 }),
  "activity_log is bounded by limit")
check(storage.tasks.last_plan_ended.plan_id == from_pilot.plan_id and storage.tasks.last_plan_ended.status == "completed",
  "the last plan to end is kept for event_state")
local from_upkeep = tasks.queue_plan({ steps = { { action = "walk_to", x = 3, y = 3 } }, source = "upkeep" })
game.tick = 174; tasks.on_tick(); game.tick = 175; tasks.on_tick()
local upkeep_log = tasks.activity_log({ since_plan_id = from_upkeep.plan_id - 1 })
check(upkeep_log.entries[1] and upkeep_log.entries[1].source == "upkeep"
  and storage.tasks.last_plan_ended.plan_id == from_pilot.plan_id,
  "an upkeep plan's end is logged but never wakes the pilot through event_state")
for i = 1, 70 do
  tasks.queue_plan({ steps = { { action = "walk_to", x = i, y = 3 } } })
  game.tick = 175 + i; tasks.on_tick()
end
check(#storage.activity_log == 64, "the activity log is a ring of 64 plan outcomes")

-- A step saved by 0.20 completes as a no-op.
game.tick = 300
storage.tasks.next_id = storage.tasks.next_id + 1
local legacy = { type = "plan", id = storage.tasks.next_id - 1, status = "waiting", current_step = 1, completed_steps = 0,
  outcomes = {}, steps = { { action = "validate_factory_component", source_tick = 1, positions = { { x = 0, y = 0 } },
  duration_seconds = 60 }, { action = "walk_to", x = 1, y = 1 } }, current_task = { type = "validate_factory_component" },
  started_tick = 290, next_check_tick = 299, observation_detail = "none" }
table.insert(storage.tasks.queue, legacy)
game.tick = 301; tasks.on_tick(); game.tick = 302; tasks.on_tick()
local legacy_status = tasks.plan_status({ plan_id = legacy.id })
check(legacy_status.status == "completed" and legacy_status.outcomes[1].result.code == "REMOVED_ACTION",
  "a persisted validate_factory_component step completes as REMOVED_ACTION")

-- A build_block step saved by 0.28, queued or running, fails as
-- REMOVED_ACTION: nothing was built, and on_tick never raises.
local function legacy_block(running)
  storage.tasks.next_id = storage.tasks.next_id + 1
  local plan = { type = "plan", id = storage.tasks.next_id - 1, status = "waiting", current_step = 1, completed_steps = 0,
    outcomes = {}, steps = { { action = "build_block", x = 0, y = 0, kind = "mining" }, { action = "walk_to", x = 1, y = 1 } },
    current_task = running and { type = "build_block", id = storage.tasks.next_id - 1 } or nil,
    started_tick = game.tick, observation_detail = "none" }
  table.insert(storage.tasks.queue, plan)
  return plan
end
for _, running in ipairs({ false, true }) do
  local block = legacy_block(running)
  local ticked = true
  for _ = 1, 3 do game.tick = game.tick + 1; ticked = ticked and pcall(tasks.on_tick) end
  local block_status = tasks.plan_status({ plan_id = block.id })
  check(ticked and block_status.status == "failed" and block_status.completed_steps == 0
    and block_status.outcomes[1].status == "failed" and block_status.outcomes[1].result.code == "REMOVED_ACTION"
    and block_status.outcomes[1].result.action == "build_block",
    string.format("a persisted %s build_block step fails as REMOVED_ACTION without raising", running and "running" or "queued"))
end

-- Upkeep gives way to queued work at the next step boundary.
local upkeep = tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 }, { action = "walk_to", x = 2, y = 2 } },
  source = "upkeep" })
game.tick = 303; tasks.on_tick()
local after_upkeep = tasks.queue_plan({ steps = { { action = "walk_to", x = 3, y = 3 } } })
game.tick = 304; tasks.on_tick(); game.tick = 305; tasks.on_tick()
local upkeep_status = tasks.plan_status({ plan_id = upkeep.plan_id })
check(upkeep_status.status == "cancelled" and upkeep_status.completed_steps == 1
  and tasks.plan_status({ plan_id = after_upkeep.plan_id }).status == "completed"
  and tasks.activity_log({ since_plan_id = upkeep.plan_id - 1 }).entries[1].code == "PREEMPTED",
  "an upkeep plan is preempted by queued work at a step boundary")

-- Deterministic recoveries.
local function scripted(results)
  local calls = 0
  return function(task)
    calls = calls + 1
    local result = results[math.min(calls, #results)]
    return type(result) == "function" and result(task) or result
  end
end
local insert_runner = package.loaded["scripts.actions.transfer"].insert
local inserted_items = {}
local original_insert_tick = insert_runner.tick
insert_runner.tick = scripted({
  function(task) inserted_items[#inserted_items + 1] = task.items; return { status = "partial", detail = "partial insert",
    outcome = { code = "PARTIAL_INSERT", transfers = { { item = "coal", requested = 5, inserted = 2, remainder = 3 } },
      target = { name = "stone-furnace", type = "furnace", position = { x = 1, y = 1 } } } } end,
  function(task) inserted_items[#inserted_items + 1] = task.items; return { status = "done", detail = "inserted" } end,
})
local refuel = tasks.queue_plan({ steps = { { action = "insert_items", x = 1, y = 1, items = { coal = 5 } } } })
for tick = 306, 370 do game.tick = tick; tasks.on_tick() end
local refuel_status = tasks.plan_status({ plan_id = refuel.plan_id })
check(refuel_status.status == "completed" and inserted_items[2].coal == 3
  and refuel_status.outcomes[1].recovery.code == "PARTIAL_INSERT" and refuel_status.outcomes[1].recovery.fix == "retry_remainder",
  "a partial insert retries its remainder once")
insert_runner.tick = original_insert_tick

local walk_tick, mine_tick = walk.tick, mine.tick
do
-- Enclosure escape: the escape takes the blocker up, walks out and puts it back
-- (move_entity's escape, covered by move_entity_test); here a scripted
-- runner stands in for it.
local escape, escape_tick
local escape_runner = { start = function(task) escape = task end, tick = function(task) return escape_tick(task) end }
tasks.register_action("move_entity", { runner = escape_runner, make_task = function() return {} end })
walk.tick = scripted({
  { status = "failed", detail = "BODY_ENCLOSED: boxed in", outcome = { code = "BODY_ENCLOSED", diagnostics = { path = {
    resolved_goal = { x = 20, y = 0.5 },
    suggested_recovery = { x = 5.5, y = 0.5, expected_name = "wooden-chest" } } } } },
  { status = "done", detail = "arrived" },
})
escape_tick = function() return { status = "done", detail = "stepped out through the wooden-chest at (5.5, 0.5): took it up and put it back" } end
local enclosed = tasks.queue_plan({ steps = { { action = "walk_to", x = 20, y = 0 } } })
for tick = 371, 374 do game.tick = tick; tasks.on_tick() end
local enclosed_status = tasks.plan_status({ plan_id = enclosed.plan_id })
check(enclosed_status.status == "completed" and escape and escape.type == "move_entity" and escape.from.x == 5.5
  and escape.to.x == 5.5 and escape.through.x == 20 and escape.through.y == 0.5 and escape.expected_name == "wooden-chest"
  and enclosed_status.outcomes[1].recovery.fix == "move_entity"
  and enclosed_status.outcomes[1].recovery.fix_detail:match("took it up and put it back"),
  "an enclosed body steps out through the suggested owned blocker, puts it back, walks again, and the outcome says so")
escape = nil
walk.tick = scripted({
  { status = "failed", detail = "BODY_ENCLOSED: boxed in", outcome = { code = "BODY_ENCLOSED", diagnostics = { path = {
    suggested_recovery = { x = 5.5, y = 0.5 } } } } },
})
escape_tick = function() return { status = "failed", detail = "MOVE_MINE_FAILED: the wooden-chest stays where it was — refusing" } end
local still_enclosed = tasks.queue_plan({ steps = { { action = "walk_to", x = 20, y = 0 } } })
for tick = 375, 380 do game.tick = tick; tasks.on_tick() end
local still_status = tasks.plan_status({ plan_id = still_enclosed.plan_id })
check(still_status.status == "failed" and still_status.outcomes[1].error:match("^BODY_ENCLOSED")
  and escape and escape.through.x == 20 and escape.through.y == 0
  and still_status.outcomes[1].recovery.fix_error:match("refusing"),
  "a failed recovery returns the original failure with the fix error; without a resolved goal it walks toward the step's target")
-- A supply that already stepped out (get_items, auto-supply) has used the
-- step's one fix: no second escape through the same blocker.
escape = nil
walk.tick = scripted({
  { status = "failed", detail = "BODY_ENCLOSED: missing 2 wood; stepping out failed: ESCAPE_FAILED: walled in",
    outcome = { code = "BODY_ENCLOSED", step_out = { attempted = true, error = "ESCAPE_FAILED: walled in" },
      diagnostics = { path = { resolved_goal = { x = 20, y = 0.5 },
        suggested_recovery = { x = 5.5, y = 0.5, expected_name = "wooden-chest" } } } } },
})
local supplied_enclosed = tasks.queue_plan({ steps = { { action = "walk_to", x = 20, y = 0 } } })
for tick = 381, 386 do game.tick = tick; tasks.on_tick() end
local supplied_status = tasks.plan_status({ plan_id = supplied_enclosed.plan_id })
check(supplied_status.status == "failed" and supplied_status.outcomes[1].code == "BODY_ENCLOSED"
  and escape == nil and supplied_status.outcomes[1].recovery == nil,
  "a BODY_ENCLOSED result whose supply already ran its step-out starts no second one")
walk.tick = walk_tick
tasks.register_action("move_entity", package.loaded["scripts.actions.move_entity"].action)
end

local reach_calls = 0
mine.tick = function()
  reach_calls = reach_calls + 1
  if reach_calls == 1 then return { status = "failed", detail = "TARGET_OUT_OF_REACH: moved", outcome = { code = "TARGET_OUT_OF_REACH" } } end
  return { status = "done", detail = "mined" }
end
local reach = tasks.queue_plan({ steps = { { action = "mine", x = 7, y = 7, count = 1 } } })
for tick = 381, 384 do game.tick = tick; tasks.on_tick() end
check(tasks.plan_status({ plan_id = reach.plan_id }).status == "completed" and reach_calls == 2,
  "an out-of-reach step re-approaches once")
mine.tick = mine_tick

local place_runner = package.loaded["scripts.actions.build"].place
local place_tick = place_runner.tick
local walked_to
_G.prototypes = { item = { ["stone-furnace"] = { place_result = { collision_box = {
  left_top = { x = -1, y = -1 }, right_bottom = { x = 1, y = 1 } } } } } }
body.position = { x = 10, y = 10 }
body.surface = { find_non_colliding_position = function(_, position) return { x = position.x, y = position.y } end }
place_runner.tick = scripted({
  { status = "failed", detail = "can't place stone-furnace at (10.0, 10.0) — CODEX_BODY_OVERLAP — walk clear" },
  { status = "done", detail = "placed" },
})
local walk_start = walk.start
walk.start = function(task) walked_to = task.target end
local overlap = tasks.queue_plan({ steps = { { action = "place_entity", name = "stone-furnace", x = 10, y = 10 } } })
for tick = 385, 390 do game.tick = tick; tasks.on_tick() end
check(tasks.plan_status({ plan_id = overlap.plan_id }).status == "completed" and walked_to
  and (walked_to.y <= 10 - 1 - 1.25 or walked_to.y >= 10 + 1 + 1.25 or walked_to.x <= 10 - 1 - 1.25 or walked_to.x >= 10 + 1 + 1.25)
  and exit_asked and exit_asked.position.x == 10 and exit_asked.proto == prototypes.item["stone-furnace"].place_result,
  "a body standing in the placement footprint walks clear (build.footprint_exit's spot) and places again")
walk.start, place_runner.tick = walk_start, place_tick

-- Footprint step-out: a plain place step still in its footprint after walking
-- clear walks to another spot beside it (a different one each time, as
-- build_plan does), up to three, the step running again after each; a walk
-- that fails tries the next spot.
do
  local build_mock = package.loaded["scripts.actions.build"]
  local plain_exit, walk_tick_before = build_mock.footprint_exit, walk.tick
  local spots, tried_counts = {}, {}
  build_mock.footprint_exit = function(_, _, position, _, tried)
    tried_counts[#tried_counts + 1] = tried and #tried or -1
    return { x = position.x, y = position.y - 3.5 - (tried and #tried or 0) }
  end
  walk.start = function(task) spots[#spots + 1] = task.target end
  local overlapped = { status = "failed", detail = "can't place stone-furnace at (10.0, 10.0) — CODEX_BODY_OVERLAP — walk clear" }
  local function place_plan(results, first_tick)
    spots, tried_counts = {}, {}
    place_runner.tick = scripted(results)
    local queued = tasks.queue_plan({ steps = { { action = "place_entity", name = "stone-furnace", x = 10, y = 10 } } })
    for tick = first_tick, first_tick + 15 do game.tick = tick; tasks.on_tick() end
    return tasks.plan_status({ plan_id = queued.plan_id })
  end
  local function distinct()
    for a = 1, #spots do for b = a + 1, #spots do
      if spots[a].x == spots[b].x and spots[a].y == spots[b].y then return false end
    end end
    return true
  end

  local third = place_plan({ overlapped, overlapped, overlapped, { status = "done", detail = "placed" } }, 391)
  check(third.status == "completed" and #spots == 3 and distinct() and tried_counts[1] == 0 and tried_counts[3] == 2
    and third.outcomes[1].recovery.exits == 3 and third.outcomes[1].recovery.fix == "walk_to",
    "a place step still in its footprint walks to a different spot beside it each time and places after the third")

  local stuck_status = place_plan({ overlapped }, 391)
  check(stuck_status.status == "failed" and #spots == 3 and stuck_status.outcomes[1].error:match("CODEX_BODY_OVERLAP")
    and stuck_status.outcomes[1].recovery.exits == 3,
    "a place step still in its footprint after three spots fails with the overlap, bounded")

  walk.tick = scripted({ { status = "failed", detail = "PATH_NOT_FOUND: no path" }, { status = "done", detail = "arrived" } })
  local rewalked = place_plan({ overlapped, { status = "done", detail = "placed" } }, 391)
  check(rewalked.status == "completed" and #spots == 2 and distinct() and rewalked.outcomes[1].recovery.exits == 2
    and rewalked.outcomes[1].recovery.fix_error == nil,
    "a walk clear of the footprint that fails tries the next spot, then the step places")

  build_mock.footprint_exit, walk.tick = plain_exit, walk_tick_before
  walk.start, place_runner.tick = walk_start, place_tick
end
body.position = { x = 0, y = 0 }
body.crafting_queue, body.crafting_queue_size = { { count = 3 } }, 1
check(tasks.cancel({ origin = "stop/supervisor", all = true }).cancelled == 0 and body.crafting_queue_size == 0, "stop cancels residual nonblocking crafting")

-- Cancel provenance: every cancel names its origin and is kept in
-- activity_log and the server log; a cancel without one is refused.
local logged = {}
_G.log = function(message) logged[#logged + 1] = message end
local walk_tick = walk.tick
walk.tick = function() return nil end
local victim = tasks.queue_plan({ steps = { { action = "walk_to", x = 5, y = 5 } } })
game.tick = 400; tasks.on_tick()
check(not pcall(tasks.cancel, { plan_id = victim.plan_id }) and storage.tasks.active.id == victim.plan_id,
  "a cancel without an origin is refused and cancels nothing")
check(tasks.cancel({ plan_id = victim.plan_id, origin = "cancel/pilot" }).cancelled == 1, "a cancel with an origin cancels")
local victim_status = tasks.plan_status({ plan_id = victim.plan_id })
local rows = tasks.activity_log({ since_plan_id = victim.plan_id - 1 }).entries
check(victim_status.status == "cancelled" and victim_status.outcomes[1].error == "CANCELLED by cancel/pilot"
  and rows[#rows].kind == "cancel" and rows[#rows].origin == "cancel/pilot" and rows[#rows].plan_id == victim.plan_id
  and rows[#rows].cancelled_count == 1 and rows[#rows].tick == 400 and rows[#rows - 1].plan_id == victim.plan_id
  and rows[#rows - 1].summary:match("CANCELLED by cancel/pilot")
  and logged[#logged]:match("cancel origin=cancel/pilot target=plan " .. victim.plan_id .. " cancelled=1 tick=400"),
  "the cancelled plan, activity_log and the server log all name who cancelled it")
tasks.queue_plan({ steps = { { action = "walk_to", x = 5, y = 5 } } })
game.tick = 401; tasks.on_tick()
check(tasks.cancel({ all = true, origin = "stop/supervisor" }).cancelled == 1 and storage.tasks.last_cancel_all_tick == 401,
  "a cancel-all records its tick for the bridge's package latch")
local stop_row = storage.activity_log[#storage.activity_log]
check(stop_row.kind == "cancel" and stop_row.all and stop_row.after_plan_id == storage.tasks.next_id - 1
  and stop_row.cancelled_count == 1 and logged[#logged]:match("target=all"),
  "a cancel-all is one activity_log row naming the newest plan at the time")
check(tasks.cancel({ plan_id = 9999, origin = "direct-task-timeout/pilot" }).cancelled == 0
  and storage.activity_log[#storage.activity_log].cancelled_count == 0,
  "even a cancel that finds nothing is logged")
require("scripts.state").init()
check(storage.tasks.last_cancel_all_tick == 401, "the last cancel-all survives a reload")
_G.log = nil

-- Surface tags (multi-surface rules 2-4). Each positional step carries the
-- surface its positions belong to: the queue_plan surface, else the
-- destination of the last travel pending in the FIFO, else the body's; a
-- travel step hands its destination to the steps after it. Remote steps,
-- crafting, reads and travel carry none.
anchor_ref = "nauvis"
game.planets = { nauvis = {}, vulcanus = {} }
local walk_start_fn = walk.start
local surface_starts = 0
walk.start = function() surface_starts = surface_starts + 1 end
local travel_runner = require("scripts.actions.travel").action.runner
local travel_tick, travel_start = travel_runner.tick, travel_runner.start
travel_runner.start, travel_runner.tick = function() end, function() return nil end
local function queued_plan(id)
  if storage.tasks.active and storage.tasks.active.id == id then return storage.tasks.active end
  for _, plan in ipairs(storage.tasks.queue) do if plan.id == id then return plan end end
end
local tagged = tasks.queue_plan({ steps = { { action = "walk_to", x = 5, y = 5 }, { action = "craft_items", recipe = "gear", crafts = 1 },
  { action = "create_platform", name = "alpha" }, { action = "travel", to = "vulcanus" }, { action = "mine", x = 2, y = 2, count = 1 } } })
local steps = queued_plan(tagged.plan_id).steps
check(steps[1]._surface == "nauvis" and steps[2]._surface == nil and steps[3]._surface == nil and steps[4]._surface == nil
  and steps[4]._to == "vulcanus" and steps[5]._surface == "vulcanus" and queued_plan(tagged.plan_id).surface == "nauvis"
  and tasks.plan_status({ plan_id = tagged.plan_id }).surface == "nauvis",
  "positional steps carry the body's surface, steps after a travel its destination; remote, crafting and travel none")
local behind = tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 } } })
check(queued_plan(behind.plan_id).steps[1]._surface == "vulcanus", "a plan queued behind a pending travel is for its destination")
local upkeep_behind = tasks.queue_plan({ source = "upkeep", steps = { { action = "walk_to", x = 1, y = 1 } } })
check(queued_plan(upkeep_behind.plan_id).steps[1]._surface == "nauvis",
  "upkeep beside a pending travel serves the body's surface, not the travel's destination")
local named = tasks.queue_plan({ surface = "nauvis", steps = { { action = "walk_to", x = 1, y = 1 } } })
local bad_ok, bad = pcall(tasks.queue_plan, { surface = "mars", steps = { { action = "walk_to", x = 1, y = 1 } } })
check(queued_plan(named.plan_id).steps[1]._surface == "nauvis" and not bad_ok and tostring(bad):match("^SURFACE_UNKNOWN"),
  "queue_plan surface names the tag; an unknown surface is refused")
local remote_plan = tasks.queue_plan({ steps = { { action = "create_platform", name = "beta" } } })
check(queued_plan(remote_plan.plan_id).surface == nil and queued_plan(remote_plan.plan_id).steps[1]._surface == nil,
  "a remote-only plan carries no surface tag")
check(not pcall(tasks.queue_plan, { source = "package:p1", steps = { { action = "travel", to = "vulcanus" } } })
  and not pcall(tasks.queue_plan, { steps = { { action = "travel", to = "mars" } } })
  and not pcall(tasks.queue_plan, { steps = { { action = "travel", to = "vulcanus", max_wait_minutes = 241 } } }),
  "travel is the pilot's, to a known surface, waiting at most 240 minutes")
tasks.cancel({ all = true, origin = "test/plans" })

-- The one cancel rule. A: active on nauvis; B: nauvis; C: vulcanus, queued
-- before any travel; F: holds a travel to vulcanus; G: vulcanus, behind F;
-- D: remote. The body leaves for platform 1: A, B and C are cancelled with
-- SURFACE_LEFT and leave the FIFO; F is exempt (its own first step then
-- fails SURFACE_MISMATCH when it starts); G, behind F's travel, and D stay.
walk.tick = function() return nil end
body.crafting_queue, body.crafting_queue_size = { { count = 2 } }, 1
game.tick = 430
local A = tasks.queue_plan({ steps = { { action = "walk_to", x = 5, y = 5 } } })
tasks.on_tick()
local B = tasks.queue_plan({ steps = { { action = "walk_to", x = 6, y = 5 } } })
local C = tasks.queue_plan({ surface = "vulcanus", steps = { { action = "walk_to", x = 7, y = 5 } } })
local F = tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 }, { action = "travel", to = "vulcanus" },
  { action = "walk_to", x = 2, y = 2 } } })
local G = tasks.queue_plan({ steps = { { action = "walk_to", x = 3, y = 3 } } })
local D = tasks.queue_plan({ steps = { { action = "create_platform", name = "gamma" } } })
check(storage.tasks.active.id == A.plan_id and #storage.tasks.queue == 5, "the FIFO holds one active and five queued plans")
anchor_ref = "platform:1"
tasks.on_body_surface_changed({ from = "nauvis", to = "platform:1", state = "aboard_platform" })
game.tick = 431; tasks.on_tick()
local function status_of(plan) return tasks.plan_status({ plan_id = plan.plan_id }) end
local a, c = status_of(A), status_of(C)
local left = a.outcomes[#a.outcomes]
local a_row
for _, row in ipairs(storage.activity_log) do if row.plan_id == A.plan_id then a_row = row end end
check(a.status == "cancelled" and left.result.code == "SURFACE_LEFT" and left.result.expected == "nauvis"
  and left.result.actual == "platform:1" and status_of(B).status == "cancelled" and c.status == "cancelled"
  and c.outcomes[1].result.code == "SURFACE_LEFT" and c.outcomes[1].result.expected == "vulcanus",
  "plans whose next positional step is for another surface are cancelled with SURFACE_LEFT")
check(a_row and a_row.code == "SURFACE_LEFT" and a_row.surface == "nauvis" and storage.tasks.last_plan_ended.surface ~= nil,
  "activity_log and the plan-ended event name the code and the plan's surface")
check(body.crafting_queue_size == 1, "a surface change never cancels hand-crafting")
local f = status_of(F)
check(f.status == "failed" and f.outcomes[1].result.code == "SURFACE_MISMATCH" and f.outcomes[1].result.expected == "nauvis"
  and f.outcomes[1].result.actual == "platform:1",
  "a plan holding a travel is exempt; a step that starts on the wrong surface fails SURFACE_MISMATCH")
check(status_of(G).status == "queued" and status_of(D).status == "queued" and #storage.tasks.queue == 2,
  "a plan behind a pending travel to its surface and a remote plan stay; cancelled plans leave queue_depth")
tasks.cancel({ all = true, origin = "test/plans" })
body.crafting_queue, body.crafting_queue_size = {}, 0

-- A plan an older version queued carries one tag for the plan: its
-- positional steps keep it.
storage.tasks.queue[1] = { type = "plan", id = 990, status = "queued", surface = "nauvis", current_step = 0,
  completed_steps = 0, outcomes = {}, source = "pilot", steps = { { action = "walk_to", x = 1, y = 1 } } }
game.tick = 432; tasks.on_tick()
local legacy = tasks.plan_status({ plan_id = 990 })
check(legacy.status == "failed" and legacy.outcomes[1].result.code == "SURFACE_MISMATCH",
  "a plan from 0.22.2 keeps its plan-wide tag on its positional steps")


-- A travel step keeps the FIFO while it waits; the step watchdog leaves a
-- deliberate wait alone; a cancel after its launch reports that the trip
-- finishes natively.
anchor_ref = "nauvis"
storage.travel = { arrivals = {} }
travel_runner.tick = function(task) task._phase = "board_wait"; return nil end
local trip = tasks.queue_plan({ steps = { { action = "travel", to = "vulcanus" }, { action = "walk_to", x = 1, y = 1 } } })
local after = tasks.queue_plan({ steps = { { action = "create_platform", name = "delta" } } })
for tick = 440, 440 + 4000, 20 do game.tick = tick; tasks.on_tick() end
check(storage.tasks.active and storage.tasks.active.id == trip.plan_id and status_of(after).status == "queued",
  "a waiting travel keeps the FIFO for over a minute without STEP_STALLED; plans behind it wait")
storage.tasks.active.current_task._launched = true
storage.travel.active = { task_id = trip.plan_id, to = "vulcanus", since_tick = game.tick }
tasks.cancel({ plan_id = trip.plan_id, origin = "stop/supervisor" })
local stopped = status_of(trip)
check(stopped.status == "cancelled" and stopped.outcomes[1].result.cancelled_after_launch == true
  and storage.travel.active.cancelled == true,
  "a cancel after the launch says the trip finishes natively")
tasks.cancel({ all = true, origin = "test/plans" })
travel_runner.tick, travel_runner.start = travel_tick, travel_start
walk.start, walk.tick = walk_start_fn, walk_tick
anchor_ref = nil

-- A 0.22.1 save upgraded in place: its running plan (one plan-wide tag, a
-- step under way) and the plan queued behind it go on while the body stands
-- on their surface.
anchor_ref = "nauvis"
storage.tasks.active = { type = "plan", id = 991, status = "running", surface = "nauvis", current_step = 1,
  completed_steps = 0, outcomes = {}, source = "pilot", started_tick = 4499, observation_detail = "none",
  final_observation_radius = 15, steps = { { action = "walk_to", x = 1, y = 1 }, { action = "mine", x = 3, y = 4, count = 1 } },
  current_task = { type = "walk_to", id = 991 } }
storage.tasks.queue[#storage.tasks.queue + 1] = { type = "plan", id = 992, status = "queued", surface = "nauvis",
  current_step = 0, completed_steps = 0, outcomes = {}, source = "pilot", observation_detail = "none",
  final_observation_radius = 15, steps = { { action = "walk_to", x = 2, y = 2 } } }
for tick = 4500, 4507 do game.tick = tick; tasks.on_tick() end
local resumed, behind = tasks.plan_status({ plan_id = 991 }), tasks.plan_status({ plan_id = 992 })
check(resumed.status == "completed" and resumed.completed_steps == 2 and behind.status == "completed",
  "a 0.22.1 plan under way and the one queued behind it finish on their own surface after the upgrade")
anchor_ref = nil

-- Step fields reach their runners: place_entity's insert map, insert_items'
-- targets (per_target or items), and the explore action.
local place_start = place_runner.start
local seen_place
place_runner.start = function(task) seen_place = task end
local insert_runner = package.loaded["scripts.actions.transfer"].insert
local insert_start = insert_runner.start
local seen_insert
insert_runner.start = function(task) seen_insert = task end
tasks.queue_plan({ steps = {
  { action = "place_entity", name = "stone-furnace", x = 1, y = 1, insert = { coal = 5 } },
  { action = "insert_items", targets = { { x = 1, y = 1 }, { x = 3, y = 1 } }, per_target = { coal = 2 } } } })
for tick = 420, 423 do game.tick = tick; tasks.on_tick() end
check(seen_place and seen_place.insert.coal == 5, "place_entity's insert map reaches the place runner")
check(seen_insert and #seen_insert.targets == 2 and seen_insert.items.coal == 2 and seen_insert.target == nil,
  "insert_items' targets and per_target counts reach the insert runner")
place_runner.start, insert_runner.start = place_start, insert_start
check(not pcall(tasks.queue_plan, { steps = { { action = "insert_items", targets = { { x = 1, y = 1 } },
  per_target = { coal = 1 }, items = { coal = 1 } } } }),
  "insert_items takes per_target or items, not both")
check(not pcall(tasks.queue_plan, { steps = { { action = "explore", max_distance = 5 } } })
  and pcall(tasks.queue_plan, { steps = { { action = "explore", max_distance = 200 } } }),
  "explore is a plan action with its own validation")
-- Blueprint and area actions are plan actions with their own validation.
check(pcall(tasks.queue_plan, { steps = {
  { action = "move_entity", from = { x = 1, y = 1 }, to = { x = 4, y = 1 } },
  { action = "blueprint_place", name = "gears", position = { x = 10, y = 10 }, direction = 4, mode = "hand" },
  { action = "build_ghosts", center = { x = 10, y = 10 }, radius = 8 },
  { action = "deconstruct_area", area = { left_top = { x = 0, y = 0 }, right_bottom = { x = 8, y = 8 } }, mode = "robots" },
  { action = "upgrade_area", center = { x = 0, y = 0 }, radius = 4, from = "transport-belt", to = "fast-transport-belt" },
  { action = "copy_settings", from = { x = 1, y = 1 }, to = { { x = 5, y = 1 } } } } }),
  "move_entity, blueprint_place, build_ghosts, deconstruct_area, upgrade_area and copy_settings queue as plan steps")
check(not pcall(tasks.queue_plan, { steps = { { action = "move_entity", from = { x = 1, y = 1 } } } })
  and not pcall(tasks.queue_plan, { steps = { { action = "deconstruct_area", center = { x = 0, y = 0 }, radius = 2, mode = "fire" } } })
  and not pcall(tasks.queue_plan, { steps = { { action = "copy_settings", from = { x = 1, y = 1 }, to = {} } } }),
  "their steps are validated when queued")
tasks.cancel({ all = true, origin = "stop/supervisor" })
-- Rows that are not plan outcomes (a blueprint stored) name the newest plan,
-- so since_plan_id reads them like cancel rows.
local newest = storage.tasks.next_id - 1
tasks.log_event({ kind = "blueprint", action = "capture", name = "gears", tick = game.tick })
local rows = tasks.activity_log({ since_plan_id = newest - 1 }).entries
local later = tasks.activity_log({ since_plan_id = newest }).entries
check(rows[#rows].kind == "blueprint" and rows[#rows].after_plan_id == newest and later[#later].kind ~= "blueprint",
  "a blueprint row in activity_log carries the newest plan ID for since_plan_id")
tasks.cancel({ all = true, origin = "stop/supervisor" })
-- A native robot move keeps the sole FIFO while waiting; native events route
-- only to that step, and cancellation/budget/surface boundaries release it.
local robot_cancelled, robot_events = 0, 0
local robot_runner = {
 start = function(task) task._deadline_tick = game.tick + 7200 end,
 tick = function() return nil end,
 waiting = function() return true end,
 cancelled = function() robot_cancelled = robot_cancelled + 1; return { code = "MOVE_ROBOT_CANCELLED", source_removed = true } end,
 on_robot_mined_entity = function() robot_events = robot_events + 1 end,
}
tasks.register_action("move_entity", { runner = robot_runner, make_task = function(step) return { mode = step.mode } end })
anchor_ref = "nauvis"
game.tick = 1000
local moving = tasks.queue_plan({ steps = {{ action="move_entity", mode="robots", from={x=1,y=1},to={x=5,y=1} }} })
tasks.on_tick()
local following = tasks.queue_plan({ steps = {{ action="mine",x=5,y=5,count=1 }} })
for tick=1001,4700 do game.tick=tick;tasks.on_tick()end
check(tasks.plan_status({plan_id=moving.plan_id}).status=="running" and tasks.plan_status({plan_id=following.plan_id}).status=="queued",
 "a pending robot move retains one active FIFO entry and outlives the ordinary step stall timeout")
tasks.on_robot_mined_entity({})
check(robot_events==1,"native robot evidence reaches only the current FIFO owner")
tasks.cancel({all=true,origin="stop/supervisor"})
local cancelled = tasks.plan_status({plan_id=moving.plan_id})
check(robot_cancelled==1 and cancelled.outcomes[1].result.source_removed,
 "FIFO cancellation preserves the robot owner's paid partial state")
tasks.on_robot_mined_entity({})
check(robot_events==1,"late robot events cannot mutate a cancelled plan")
game.tick=5000
local budgeted=tasks.queue_plan({steps={{action="move_entity",mode="robots",from={x=1,y=1},to={x=5,y=1}}}})
tasks.on_tick();game.tick=5000+570*60;tasks.on_tick()
local exhausted=tasks.plan_status({plan_id=budgeted.plan_id})
check(exhausted.status=="failed" and exhausted.outcomes[1].result.code=="PLAN_BUDGET_EXCEEDED"
 and exhausted.outcomes[1].result.cancelled.source_removed and robot_cancelled==2,
 "plan budget cancellation includes paid native partial state")
game.tick=40000
local offsurface=tasks.queue_plan({steps={{action="move_entity",mode="robots",from={x=1,y=1},to={x=5,y=1}}}})
tasks.on_tick();anchor_ref="vulcanus";tasks.on_body_surface_changed({});game.tick=40001;tasks.on_tick()
local left=tasks.plan_status({plan_id=offsurface.plan_id}).outcomes[1].result
check(left.code=="SURFACE_LEFT" and left.relocation.source_removed and robot_cancelled==3,
 "leaving the planet cancels native pending ownership and retains partial state")
-- Upkeep pending targets survive queued reads and preemption without
-- claiming that an unfinished transfer happened.
anchor_ref=nil
local selection={tick=game.tick,refuel={selected={{unit=10,position={x=10,y=2},item="coal",count=10}}}}
local upkeep=tasks.queue_plan({source="upkeep",steps={{action="insert_items",x=10,y=2,items={coal=10}},
  {action="insert_items",x=20,y=2,items={coal=10}}}},selection)
local pending=tasks.plan_status({plan_id=upkeep.plan_id})
check(pending.upkeep_selection==selection and #pending.upkeep.unfinished_targets==2
  and pending.upkeep.unfinished_targets[2].position.x==20
  and pending.upkeep.unfinished_targets[2].requested_items.coal==10
  and pending.upkeep.unfinished_targets[2].state=="not_started" and #pending.outcomes==0,
  "queued upkeep exposes exact pending targets and requested amounts independently of outcomes")
local next_work=tasks.queue_plan({steps={{action="walk_to",x=2,y=2}}})
game.tick=40002;tasks.on_tick();game.tick=40003;tasks.on_tick()
local ended=tasks.plan_status({plan_id=upkeep.plan_id})
check(ended.status=="cancelled" and ended.upkeep.preempted and ended.completed_steps==1
  and #ended.upkeep.unfinished_targets==1 and ended.upkeep.unfinished_targets[1].step==2
  and ended.upkeep.unfinished_targets[1].position.x==20
  and ended.upkeep.unfinished_targets[1].state=="not_started",
  "preemption retains the exact unattempted target while preserving the completed first step")
local rows=tasks.activity_log({limit=64}).entries;local saved
for _,row in ipairs(rows) do if row.plan_id==upkeep.plan_id then saved=row end end
check(saved.upkeep.unfinished_targets[1].position.x==20 and saved.upkeep.selection_tick==selection.tick,
  "bounded activity history retains unfinished upkeep target identity after preemption")

-- Upkeep beside pending work: tasks.upkeep_room says when it may take the
-- body, and it gives way only to work that would take the body now.
for tick = 40004, 40010 do game.tick = tick; tasks.on_tick() end
check(not storage.tasks.active and #storage.tasks.queue == 0 and tasks.upkeep_room() == "idle",
  "upkeep has room on an idle FIFO")
local finished_tick = storage.tasks.last_finished_tick
storage.tasks.last_finished_tick = nil
check(tasks.upkeep_room() == nil, "after an emergency stop upkeep has no room until a plan finishes")
storage.tasks.last_finished_tick = finished_tick
local ended_steps = {}
tasks.set_upkeep_listener(function(plan, index, status) ended_steps[#ended_steps + 1] = plan.id .. ":" .. index .. ":" .. status end)
inspected = 0
local parked_wait = tasks.queue_plan({ steps = { { action = "wait_for_item", x = 2, y = 2, inventory = "output",
  item = "iron-plate", count = 99 } } })
game.tick = 40011; tasks.on_tick()
check(tasks.plan_status({ plan_id = parked_wait.plan_id }).status == "waiting" and tasks.upkeep_room() == "busy",
  "upkeep has room while the FIFO holds only a parked wait")
local _, wait_reserved = tasks.upkeep_room()
check(wait_reserved and wait_reserved["iron-plate"] == "carried",
  "upkeep beside a parked wait uses only what the body carries of the item it counts")
local blocked = tasks.queue_plan({ steps = { { action = "walk_to", x = 4, y = 4 } }, after_plan_id = parked_wait.plan_id })
check(tasks.upkeep_room() == "busy", "a plan waiting on its pending predecessor leaves upkeep room")
local ready = tasks.queue_plan({ steps = { { action = "walk_to", x = 4, y = 4 } } })
check(tasks.upkeep_room() == nil, "a queued plan that would take the body leaves upkeep no room")
tasks.cancel({ origin = "test/plans", plan_id = ready.plan_id })
local beside = tasks.queue_plan({ source = "upkeep", steps = { { action = "walk_to", x = 1, y = 1 },
  { action = "walk_to", x = 2, y = 1 } } })
check(tasks.upkeep_room() == nil, "never a second upkeep plan while one is pending")
for tick = 40012, 40016 do game.tick = tick; tasks.on_tick() end
local beside_status = tasks.plan_status({ plan_id = beside.plan_id })
check(beside_status.status == "completed" and beside_status.completed_steps == 2
  and tasks.plan_status({ plan_id = blocked.plan_id }).status == "queued",
  "upkeep runs past a parked wait and a blocked plan, and they never pre-empt it")
check(table.concat(ended_steps, ",") == beside.plan_id .. ":1:completed," .. beside.plan_id .. ":2:completed",
  "each upkeep step's end reaches the upkeep listener with its index and status")
-- A wait whose deadline passes while upkeep holds the body gets its last
-- read once upkeep gives way at its next step boundary.
tasks.cancel({ origin = "test/plans", plan_id = blocked.plan_id })
tasks.cancel({ origin = "test/plans", plan_id = parked_wait.plan_id })
inspected = 0
local short_wait = tasks.queue_plan({ steps = { { action = "wait_for_item", x = 2, y = 2, inventory = "output",
  item = "iron-plate", count = 1, timeout_seconds = 1 } } })
game.tick = 40020; tasks.on_tick()
check(tasks.plan_status({ plan_id = short_wait.plan_id }).status == "waiting", "the short wait parks")
local holder = tasks.queue_plan({ source = "upkeep", steps = { { action = "walk_to", x = 1, y = 1 },
  { action = "walk_to", x = 2, y = 1 }, { action = "walk_to", x = 3, y = 1 } } })
game.tick = 40021; tasks.on_tick()
check(storage.tasks.active and storage.tasks.active.id == holder.plan_id, "upkeep holds the body")
game.tick = 40200; tasks.on_tick()
local holder_status, wait_status = tasks.plan_status({ plan_id = holder.plan_id }), tasks.plan_status({ plan_id = short_wait.plan_id })
check(holder_status.status == "cancelled" and holder_status.completed_steps == 1 and wait_status.status ~= "failed",
  "a wait due for its last read pre-empts upkeep instead of expiring under it")
game.tick = 40201; tasks.on_tick()
check(tasks.plan_status({ plan_id = short_wait.plan_id }).status == "completed",
  "the met wait completes on its last read")

-- A plan whose craft step waits on hand-crafting lends the body to upkeep:
-- it keeps its place ahead of later work and takes the body back at the
-- upkeep's next step boundary once the crafting ends.
local craft_tick = craft.tick
craft.tick = function() if body.crafting_queue_size > 0 then return nil end return { status = "done", detail = "crafted" } end
body.crafting_queue_size = 2
starts = {}
body.force = { recipes = { gear = { products = { { type = "item", name = "gear", amount = 1 } },
  ingredients = { { type = "item", name = "iron-plate", amount = 2 }, { type = "fluid", name = "water", amount = 1 } } } } }
local host = tasks.queue_plan({ steps = { { action = "craft_items", recipe = "gear", crafts = 2, wait_for_completion = true },
  { action = "walk_to", x = 5, y = 5 } } })
local later = tasks.queue_plan({ steps = { { action = "walk_to", x = 6, y = 6 } } })
game.tick = 40300; tasks.on_tick()
check(storage.tasks.active and storage.tasks.active.id == host.plan_id and tasks.upkeep_room() == "busy",
  "a running craft step that waits on hand-crafting leaves upkeep room, whatever is queued behind it")
local _, craft_reserved = tasks.upkeep_room()
check(craft_reserved and craft_reserved.gear and craft_reserved["iron-plate"] and not craft_reserved.water,
  "beside a lending craft upkeep is told the items that craft makes or uses, so it never takes the craft's products")
local guest = tasks.queue_plan({ source = "upkeep", steps = { { action = "walk_to", x = 1, y = 1 },
  { action = "walk_to", x = 2, y = 1 }, { action = "walk_to", x = 3, y = 1 } } })
game.tick = 40301; tasks.on_tick()
check(storage.tasks.active == nil and storage.tasks.queue[1].id == host.plan_id and storage.tasks.queue[1].lent
  and tasks.plan_status({ plan_id = host.plan_id }).status == "running",
  "the crafting plan lends the body and keeps its place at the queue head, still running")
game.tick = 40302; tasks.on_tick()
check(storage.tasks.active and storage.tasks.active.id == guest.plan_id
  and tasks.plan_status({ plan_id = guest.plan_id }).completed_steps == 1
  and tasks.plan_status({ plan_id = later.plan_id }).status == "queued",
  "only upkeep runs before the lending plan, and later work does not pre-empt it")
body.crafting_queue_size = 0
game.tick = 40303; tasks.on_tick()
local guest_status = tasks.plan_status({ plan_id = guest.plan_id })
check(guest_status.status == "cancelled" and guest_status.completed_steps == 1,
  "upkeep gives way at its next step boundary once the crafting ends")
for tick = 40305, 40310 do game.tick = tick; tasks.on_tick() end
local host_status = tasks.plan_status({ plan_id = host.plan_id })
check(host_status.status == "completed" and tasks.plan_status({ plan_id = later.plan_id }).status == "completed"
  and storage.tasks.records[host.plan_id].plan.finished_tick <= storage.tasks.records[later.plan_id].plan.started_tick,
  "the lending plan finishes before the work queued after it starts")
-- A craft never lends the body to upkeep that would move its items.
body.crafting_queue_size = 2
local keeper = tasks.queue_plan({ steps = { { action = "craft_items", recipe = "gear", crafts = 2, wait_for_completion = true } } })
game.tick = 40320; tasks.on_tick()
local taker = tasks.queue_plan({ source = "upkeep", steps = { { action = "insert_items", x = 1, y = 1, items = { ["iron-plate"] = 1 } } } })
game.tick = 40321; tasks.on_tick()
check(storage.tasks.active and storage.tasks.active.id == keeper.plan_id and not storage.tasks.active.lent,
  "a craft keeps the body from an upkeep plan that would move what it makes or uses")
tasks.cancel({ origin = "test/plans", plan_id = taker.plan_id })
body.crafting_queue_size = 0
for tick = 40322, 40326 do game.tick = tick; tasks.on_tick() end
craft.tick = craft_tick
body.force = nil

-- Upkeep beside a parked wait walks back to where the body stood even when
-- it ends early, pre-empted or on a failed step, so the wait still reads its
-- target from there instead of failing out of range.
local walk_tick = walk.tick
walk.tick = function(task) body.position = { x = task.target.x, y = task.target.y }; return { status = "done", detail = "walked" } end
body.position = { x = 0, y = 0 }
local function far_upkeep(second)
  return tasks.queue_plan({ source = "upkeep", steps = { { action = "walk_to", x = 60, y = 0 }, second,
    { action = "walk_to", x = 0, y = 0, arrival_mode = "vicinity", arrival_radius = 2, upkeep_return = true } } })
end
game.tick = 41000
local far_wait = tasks.queue_plan({ steps = { { action = "wait_for_item", x = 2, y = 2, inventory = "output",
  item = "iron-plate", count = 99 } } })
tasks.on_tick()
local far = far_upkeep({ action = "walk_to", x = 61, y = 0 })
game.tick = 41001; tasks.on_tick()
check(storage.tasks.active and storage.tasks.active.id == far.plan_id and body.position.x == 60,
  "upkeep beside the parked wait has walked 60 tiles from it")
local pilot = tasks.queue_plan({ steps = { { action = "walk_to", x = 5, y = 5 } } })
game.tick = 41002; tasks.on_tick()
local far_status = tasks.plan_status({ plan_id = far.plan_id })
check(far_status.status == "cancelled" and far_status.upkeep.preempted and far_status.completed_steps == 1
  and far_status.outcomes[2].step == 3 and far_status.outcomes[2].status == "completed"
  and far_status.upkeep.unfinished_targets[1].step == 2 and far_status.upkeep.unfinished_targets[1].state == "not_started"
  and body.position.x == 0 and body.position.y == 0,
  "pre-empted upkeep skips its remaining work but walks back before giving way")
local far_row
for _, row in ipairs(storage.activity_log) do if row.plan_id == far.plan_id then far_row = row end end
check(far_row and far_row.code == "PREEMPTED" and far_row.summary:match("^cancelled at step 2/3 walk_to: PREEMPTED"),
  "the activity_log row of pre-empted upkeep names the first step it skipped")
for tick = 41003, 41031 do game.tick = tick; tasks.on_tick() end
check(tasks.plan_status({ plan_id = pilot.plan_id }).status == "completed"
  and tasks.plan_status({ plan_id = far_wait.plan_id }).status == "waiting",
  "the parked wait keeps reading its target after the pre-empted upkeep")
body.position = { x = 0, y = 0 }
local failing = far_upkeep({ action = "mine", x = 1, y = 1 })
for tick = 41032, 41036 do game.tick = tick; tasks.on_tick() end
local failing_status = tasks.plan_status({ plan_id = failing.plan_id })
check(failing_status.status == "failed" and failing_status.completed_steps == 1
  and failing_status.outcomes[2].status == "failed" and failing_status.outcomes[3].step == 3
  and failing_status.outcomes[3].status == "completed" and body.position.x == 0
  and tasks.plan_status({ plan_id = far_wait.plan_id }).status == "waiting",
  "upkeep whose step fails still walks back, ends failed, and the parked wait keeps reading")
local failing_row
for _, row in ipairs(storage.activity_log) do if row.plan_id == failing.plan_id then failing_row = row end end
check(failing_row and failing_row.summary:match("^failed at step 2/3 mine"),
  "the activity_log row names the failed step, not the walk back after it")
tasks.cancel({ origin = "test/plans", plan_id = far_wait.plan_id })
walk.tick = walk_tick
-- Hand service is charged to the machines an insert actually served,
-- shared among them (factory_status hand_seconds).
local autonomy_mod = require("scripts.autonomy")
local charged, on_body_time = {}, autonomy_mod.on_body_time
autonomy_mod.on_body_time = function(at, ticks) charged[#charged + 1] = { x = at.x, ticks = ticks } end
local insert_runner = package.loaded["scripts.actions.transfer"].insert
local insert_tick, insert_ticks = insert_runner.tick, 0
insert_runner.tick = function()
  insert_ticks = insert_ticks + 1
  if insert_ticks < 40 then return nil end
  return { status = "done", detail = "done", outcome = { targets = { { x = 7, y = 1 }, { x = 8, y = 1 } } } }
end
game.tick = 50000
tasks.queue_plan({ steps = { { action = "insert_items", targets = { { x = 7, y = 1 }, { x = 8, y = 1 } }, items = { coal = 1 } } } })
for tick = 50001, 50060 do game.tick = tick; tasks.on_tick() end
check(#charged == 2 and charged[1].x == 7 and charged[2].x == 8 and charged[1].ticks == charged[2].ticks
  and charged[1].ticks >= 15 and charged[1].ticks <= 25,
  "a multi-target insert charges its body time to each machine it served, shared")
insert_runner.tick, autonomy_mod.on_body_time = insert_tick, on_body_time

-- The plan-boundary upkeep pass: just before a queued pilot or package plan
-- starts, the boundary hook (chores.boundary_upkeep) may queue one upkeep
-- plan; it runs first, the plan it went ahead of never pre-empts it, and it
-- walks back before that plan starts.
walk.tick = function(task) body.position = { x = task.target.x, y = task.target.y }; return { status = "done", detail = "walked" } end
body.position, storage.tasks.work_sites = { x = 0, y = 0 }, nil
local boundary_rooms, boundary = {}, nil
tasks.set_boundary_upkeep(function(tick)
  boundary_rooms[#boundary_rooms + 1] = tasks.upkeep_room(true) or "none"
  if #boundary_rooms ~= 2 then return nil end
  boundary = tasks.queue_plan({ source = "upkeep", steps = { { action = "walk_to", x = 30, y = 0 },
    { action = "walk_to", x = 31, y = 0 }, { action = "walk_to", x = body.position.x, y = body.position.y,
      arrival_mode = "vicinity", arrival_radius = 2, upkeep_return = true } } }, { room = "boundary", tick = tick })
  return boundary.plan_id
end)
game.tick = 60000
local plan_a = tasks.queue_plan({ steps = { { action = "walk_to", x = 10, y = 0 } } })
local plan_b = tasks.queue_plan({ steps = { { action = "walk_to", x = 12, y = 0 } } })
for tick = 60000, 60012 do game.tick = tick; tasks.on_tick() end
local boundary_status = boundary and tasks.plan_status({ plan_id = boundary.plan_id })
local b_record = storage.tasks.records[plan_b.plan_id]
check(boundary_rooms[1] == "boundary" and boundary_rooms[2] == "boundary" and boundary_status
  and boundary_status.status == "completed" and boundary_status.completed_steps == 3
  and storage.tasks.records[plan_a.plan_id].plan.finished_tick <= storage.tasks.records[boundary.plan_id].plan.started_tick
  and b_record and b_record.plan.status == "completed"
  and storage.tasks.records[boundary.plan_id].plan.finished_tick <= b_record.plan.started_tick,
  "between back-to-back plans the boundary upkeep plan runs first, to its end, and the next plan starts after it")
check(body.position.x == 12 and storage.tasks.work_sites and #storage.tasks.work_sites == 1
  and storage.tasks.work_sites[1].x == 0,
  "the next plan starts where the body stood (the walk back); plans beginning near one site keep one work site")
-- Work at a far site keeps the base among the work sites, however many
-- plans begin there; at most four sites are kept, newest first.
for i, x in ipairs({ 300, 310, 600, 900, 1200, 1500 }) do
  tasks.queue_plan({ steps = { { action = "walk_to", x = x, y = 0 } } })
  for tick = 60020 + i * 10, 60028 + i * 10 do game.tick = tick; tasks.on_tick() end
  if i == 3 then
    check(#storage.tasks.work_sites == 2 and storage.tasks.work_sites[1].x == 300 and storage.tasks.work_sites[2].x == 0,
      "two plans beginning at a far site leave the base a work site")
  end
end
local site_xs = {}
for _, site in ipairs(storage.tasks.work_sites) do site_xs[#site_xs + 1] = site.x end
check(table.concat(site_xs, ",") == "1200,900,600,300", "at most four work sites are kept, newest first")
-- The boundary pass spares every item the plan it goes ahead of names: an
-- upkeep plan never spends the fuel that plan was built around.
local boundary_reserved
tasks.set_boundary_upkeep(function()
  local _, reserved = tasks.upkeep_room(true)
  boundary_reserved = reserved
  return nil
end)
game.tick = 60200
body.force = { recipes = { gear = { products = { { type = "item", name = "gear", amount = 1 } },
  ingredients = { { type = "item", name = "iron-plate", amount = 2 } } } } }
local fueling = tasks.queue_plan({ steps = {
  { action = "insert_items", targets = { { x = 1, y = 1 }, { x = 2, y = 1 } }, per_target = { coal = 20 } },
  { action = "insert_items", x = 3, y = 1, items = { ["automation-science-pack"] = 5 } },
  { action = "craft_items", recipe = "gear", crafts = 1 } } })
game.tick = 60201; tasks.on_tick()
check(boundary_reserved and boundary_reserved.coal == true and boundary_reserved["automation-science-pack"] == true
  and boundary_reserved["iron-plate"] == true and boundary_reserved.gear == true,
  "the boundary pass spares the fuel, packs and craft items of the plan about to start")
tasks.cancel({ origin = "test/plans", plan_id = fueling.plan_id })
body.force = nil
tasks.set_boundary_upkeep(nil)
walk.tick = walk_tick

-- A stop silences upkeep until a plan finishes; one with keep_upkeep (the
-- supervisor's retained-work reconciliation) leaves it on, idle from then.
game.tick = 60100
tasks.cancel({ all = true, origin = "stop/supervisor" })
check(tasks.upkeep_room() == nil and storage.tasks.last_finished_tick == nil, "an emergency stop leaves upkeep no room")
game.tick = 60101
tasks.cancel({ all = true, origin = "stop/supervisor", keep_upkeep = true })
check(tasks.upkeep_room() == "idle" and storage.tasks.last_finished_tick == 60101
  and storage.tasks.last_cancel_all_tick == 60101,
  "a stop with keep_upkeep cancels like any stop but leaves upkeep its room")

-- needs and queued demand: item totals read from the steps at queue time,
-- summed over the plans the FIFO holds against carried items; nothing reserved.
_G.prototypes = { item = { ["stone-furnace"] = {}, coal = {}, ["iron-gear-wheel"] = {}, ["burner-mining-drill"] = {} },
  entity = { ["stone-furnace"] = { items_to_place_this = { { name = "stone-furnace", count = 1 } } } },
  recipe = { ["iron-gear-wheel"] = { ingredients = { { type = "item", name = "iron-plate", amount = 2 } } } } }
storage.tasks.queue, storage.tasks.active = {}, nil
body.get_item_count = function(name) return name == "coal" and 20 or 0 end
local smelting = tasks.queue_plan({ steps = {
  { action = "get_items", item = "iron-gear-wheel", count = 10 },
  { action = "build_layout", anchor = { x = 0, y = 0 }, entities = { { name = "stone-furnace", dx = 0, dy = 0, insert = { coal = 5 } },
    { name = "stone-furnace", dx = 2, dy = 0, insert = { coal = 5 } }, { name = "burner-mining-drill", dx = 0, dy = 2 } },
    connections = { { kind = "belt", prototype = "transport-belt", from = { dx = 0, dy = 0 }, to = { dx = 9, dy = 0 } } } },
  { action = "craft_items", recipe = "iron-gear-wheel", crafts = 3 },
  { action = "insert_items", targets = { { x = 1, y = 1 }, { x = 3, y = 1 } }, per_target = { coal = 4 } },
  { action = "place_entity", name = "stone-furnace", x = 6, y = 6 },
  { action = "build_layout", anchor = { x = 0, y = 0 }, mode = "ghosts", entities = { { name = "stone-furnace", dx = 0, dy = 0 } } },
} })
local n = smelting.needs or {}
check(n["iron-gear-wheel"] == 10 and n["stone-furnace"] == 3 and n.coal == 18 and n["burner-mining-drill"] == 1
  and n["iron-plate"] == 6 and n["transport-belt"] == nil,
  "queue_plan returns needs: placed, starter, inserted (per target) and crafted-from items, a fetch's count; "
    .. "no connection pieces, no ghosts")
local refuel = tasks.queue_plan({ steps = { { action = "get_items", item = "coal", count = 5 },
  { action = "insert_items", x = 1, y = 1, items = { coal = 3 } } } })
check(refuel.needs.coal == 5, "a fetch and a later use of the same item count once, the larger")
check(tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 } } }).needs == nil, "a plan that takes nothing has no needs")
-- A plan that crafts what it places needs only the craft's ingredients; what
-- it places beyond that still counts.
prototypes.item.stone = {}
prototypes.recipe["stone-furnace"] = { products = { { type = "item", name = "stone-furnace", amount = 1 } },
  ingredients = { { type = "item", name = "stone", amount = 5 } } }
local furnaces = {}
for i = 1, 5 do furnaces[i] = { name = "stone-furnace", dx = 2 * i, dy = 0 } end
local crafted = tasks.queue_plan({ steps = { { action = "craft_items", recipe = "stone-furnace", crafts = 4 },
  { action = "build_layout", anchor = { x = 0, y = 0 }, entities = furnaces } } }).needs
check(crafted.stone == 20 and crafted["stone-furnace"] == 1,
  "crafted items count against the plan's own use: 5 furnaces placed, 4 crafted, 1 needed")
tasks.cancel({ origin = "test/plans", plan_id = storage.tasks.queue[#storage.tasks.queue].id })
local demand = tasks.queued_demand(10)
check(demand.queued_demand.coal == 23 and demand.queued_demand["stone-furnace"] == 3 and demand.short_by.coal == 3
  and demand.short_by["stone-furnace"] == 3 and demand.short_by["iron-gear-wheel"] == 10 and demand.omitted_short_by == nil,
  "queued_demand sums every queued plan; short_by is what carried items and stock leave uncovered")
local top = tasks.queued_demand(2)
check(top.queued_demand.coal == 23 and top.queued_demand["iron-gear-wheel"] == 10 and top.omitted_queued_demand == 3,
  "each total keeps its largest items and counts the rest")
storage.tasks.active = table.remove(storage.tasks.queue, 1)
storage.tasks.active.current_step = 4
local running = tasks.queued_demand(10)
check(running.queued_demand.coal == 13 and running.queued_demand["stone-furnace"] == 1
  and running.queued_demand["iron-gear-wheel"] == nil, "the running plan counts from its current step on")
storage.tasks.queue, storage.tasks.active = {}, nil
check(tasks.queued_demand(10) == nil, "an empty FIFO has no queued demand")

-- A pilot queue_plan sent again with its client_key (the MCP layer's retry
-- after a lost answer) gets the plan the first call queued.
;(function() -- a function of its own: the main chunk is at its local limit
local walk_step = function() return { { action = "walk_to", x = 3, y = 3 } } end
local keyed = tasks.queue_plan({ steps = walk_step(), client_key = "key-1" })
game.tick = game.tick + 5
local retried = tasks.queue_plan({ steps = walk_step(), client_key = "key-1" })
local other = tasks.queue_plan({ steps = walk_step(), client_key = "key-2" })
local unkeyed = tasks.queue_plan({ steps = walk_step() })
check(retried.plan_id == keyed.plan_id and retried.duplicate == true and retried.tick == keyed.tick
  and other.plan_id ~= keyed.plan_id and unkeyed.plan_id ~= other.plan_id and #storage.tasks.queue == 3,
  "a queue_plan sent again with its client_key returns the first plan, queued once; other keys and none queue anew")
for i = 1, tasks.MAX_CLIENT_KEYS do tasks.queue_plan({ steps = walk_step(), client_key = "fill-" .. i }) end
local evicted = tasks.queue_plan({ steps = walk_step(), client_key = "key-1" })
check(#storage.tasks.client_keys == tasks.MAX_CLIENT_KEYS and evicted.plan_id ~= keyed.plan_id
  and storage.tasks.client_keys[1].key == "fill-2",
  "the client keys are a bounded ring: the oldest is forgotten first")
check(not pcall(tasks.queue_plan, { steps = walk_step(), client_key = string.rep("k", 65) })
  and not pcall(tasks.queue_plan, { steps = walk_step(), client_key = 7 }), "a client_key is a string of 1-64 characters")
storage.tasks.queue, storage.tasks.active = {}, nil
end)()

-- A partial insert's retry reports both attempts against the request; a
-- plan whose last step only met a full target satisfies its chain; a
-- dependent keeps its predecessor's final status past the record's pruning.
;(function()
local insert_runner = package.loaded["scripts.actions.transfer"].insert
local original = insert_runner.tick
local function run(n) for _ = 1, n do game.tick = game.tick + 1; tasks.on_tick() end end
local target = { name = "rocket-silo", type = "rocket-silo", position = { x = 1, y = 1 } }
insert_runner.tick = scripted({
  { status = "partial", detail = "partial insert", outcome = { code = "PARTIAL_INSERT", total_inserted = 1, target = target,
    transfers = { { item = "rocket-fuel", requested = 10, available = 48, inserted = 1, remainder = 9, reason = "TARGET_CAPACITY" } } } },
  { status = "failed", detail = "couldn't insert anything into the rocket-silo", outcome = { code = "ZERO_PROGRESS", total_inserted = 0,
    target = target, transfers = { { item = "rocket-fuel", requested = 9, available = 47, inserted = 0, remainder = 9,
      reason = "TARGET_REJECTED_ITEM" } } } },
})
local seeded = tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 },
  { action = "insert_items", x = 1, y = 1, items = { ["rocket-fuel"] = 10 } } } })
local feeds = tasks.queue_plan({ steps = { { action = "walk_to", x = 2, y = 2 } }, after_plan_id = seeded.plan_id })
run(90)
local seeded_status = tasks.plan_status({ plan_id = seeded.plan_id })
local ending = seeded_status.outcomes[#seeded_status.outcomes]
local row = ending.result.transfers[1]
check(seeded_status.status == "partial" and ending.code == "PARTIAL_INSERT" and row.inserted == 1 and row.requested == 10
  and row.remainder == 9 and row.reason == "TARGET_CAPACITY" and ending.result.retry.code == "ZERO_PROGRESS"
  and ending.result.first_inserted == 1 and ending.recovery.fix == "retry_remainder",
  "the retry of a partial insert keeps the first attempt's transfer: 1 of 10 inserted, the rest refused at capacity")
check(seeded_status.satisfies_chain == true and tasks.plan_status({ plan_id = feeds.plan_id }).status == "completed",
  "a plan whose last step only met a full target satisfies its chain: the plan after it runs")

insert_runner.tick = scripted({
  { status = "partial", detail = "partial insert", outcome = { code = "PARTIAL_INSERT", total_inserted = 1, target = target,
    transfers = { { item = "coal", requested = 5, available = 1, inserted = 1, remainder = 4, reason = "INSUFFICIENT_CARRIED_ITEMS" } } } },
  { status = "failed", detail = "I have none", outcome = { code = "ZERO_PROGRESS", total_inserted = 0, target = target,
    transfers = { { item = "coal", requested = 4, available = 0, inserted = 0, remainder = 4, reason = "NO_CARRIED_ITEMS" } } } },
})
local short = tasks.queue_plan({ steps = { { action = "insert_items", x = 1, y = 1, items = { coal = 5 } } } })
local after_short = tasks.queue_plan({ steps = { { action = "walk_to", x = 2, y = 2 } }, after_plan_id = short.plan_id })
run(90)
local short_status = tasks.plan_status({ plan_id = short.plan_id })
local short_row = short_status.outcomes[1].result.transfers[1]
check(short_status.status == "partial" and short_row.inserted == 1 and short_row.reason == "INSUFFICIENT_CARRIED_ITEMS"
  and short_status.outcomes[1].error == nil and short_status.satisfies_chain == nil
  and tasks.plan_status({ plan_id = after_short.plan_id }).status == "cancelled",
  "a retry that found none carried still reports the first insert; a short insert does not satisfy the chain")

-- The retry failed for another reason (its target gone, no transfer row):
-- the remainder takes the retry's code, not the first attempt's capacity.
insert_runner.tick = scripted({
  { status = "partial", detail = "partial insert", outcome = { code = "PARTIAL_INSERT", total_inserted = 1, target = target,
    transfers = { { item = "rocket-fuel", requested = 10, available = 48, inserted = 1, remainder = 9, reason = "TARGET_CAPACITY" } } } },
  { status = "failed", detail = "TRANSFER_TARGET_MISSING: no rocket-silo at (1, 1)",
    outcome = { code = "TRANSFER_TARGET_MISSING" } },
})
local gone = tasks.queue_plan({ steps = { { action = "insert_items", x = 1, y = 1, items = { ["rocket-fuel"] = 10 } } } })
local after_gone = tasks.queue_plan({ steps = { { action = "walk_to", x = 2, y = 2 } }, after_plan_id = gone.plan_id })
run(90)
local gone_status = tasks.plan_status({ plan_id = gone.plan_id })
local gone_row = gone_status.outcomes[1].result.transfers[1]
check(gone_status.status == "partial" and gone_row.inserted == 1 and gone_row.reason == "TRANSFER_TARGET_MISSING"
  and gone_status.satisfies_chain == nil and tasks.plan_status({ plan_id = after_gone.plan_id }).status == "cancelled",
  "a retry that failed for another reason keeps its own code: the chain is not satisfied")
insert_runner.tick = original

-- The predecessor's record is pruned while its dependent still waits: the
-- dependent kept its final status and runs.
local hold = { done = false }
tasks.register_action("test_hold", { runner = { start = function() end,
  tick = function() if hold.done then return { status = "done", detail = "held" } end end,
  waiting = function() return true end }, make_task = function() return {} end })
local first = tasks.queue_plan({ steps = { { action = "walk_to", x = 3, y = 3 } } })
local holder = tasks.queue_plan({ steps = { { action = "test_hold" } } })
local later = tasks.queue_plan({ steps = { { action = "walk_to", x = 4, y = 4 } }, after_plan_id = first.plan_id })
run(3)
check(tasks.plan_status({ plan_id = first.plan_id }).status == "completed" and storage.tasks.active
  and storage.tasks.active.id == holder.plan_id, "the predecessor completed while another plan holds the body")
storage.tasks.records[first.plan_id] = nil -- pruned after RECORD_TTL
hold.done = true
run(3)
check(tasks.plan_status({ plan_id = later.plan_id }).status == "completed",
  "a plan whose predecessor's record was pruned still runs: it kept the predecessor's final status")

-- A started plan passed its predecessor check: a parked wait comes back to
-- the queue and is never cancelled for a pruned predecessor.
local base = tasks.queue_plan({ steps = { { action = "walk_to", x = 3, y = 3 } } })
local parked = tasks.queue_plan({ steps = { { action = "wait_for_research", technology = "automation", timeout_seconds = 300 } },
  after_plan_id = base.plan_id })
body.force = body.force or {}
body.force.technologies = { automation = { researched = false } }
body.force.current_research = { name = "automation" }
run(3)
local waiting = storage.tasks.queue[1]
check(waiting and waiting.id == parked.plan_id and waiting.status == "waiting", "the dependent started and parked")
storage.tasks.records[base.plan_id], waiting.predecessor_final = nil, nil
run(40)
check(tasks.plan_status({ plan_id = parked.plan_id }).status == "waiting",
  "a started plan is never cancelled for its predecessor's pruned record")
storage.tasks.queue, storage.tasks.active = {}, nil
end)()

-- A plan_status payload larger than one tick's encoding is never encoded
-- whole in the RPC's tick: it is a job whose result is written over ticks
-- (trial 0013: one plan_status took 17.5 ms, its median 0.3 ms). A small
-- one is answered at once.
;(function()
  _G.helpers = _G.helpers or { table_to_json = dofile(here .. "/table_to_json.lua") }
  local jobs = require("scripts.jobs")
  storage.tasks.queue, storage.tasks.active, storage.jobs = {}, nil, nil
  local small = tasks.queue_plan({ steps = { { action = "walk_to", x = 1, y = 1 } } })
  local direct = tasks.plan_status({ plan_id = small.plan_id })
  check(direct.plan_id == small.plan_id and direct.job_id == nil, "a small plan_status is answered at once")
  local plan = storage.tasks.queue[1]
  for i = 1, 120 do
    plan.outcomes[i] = { step = 1, action = "walk_to", status = "completed",
      result = { placed = { { name = "transport-belt", x = i, y = 0 }, { name = "transport-belt", x = i, y = 1 } } } }
  end
  local answer = tasks.plan_status({ plan_id = small.plan_id })
  check(answer.job_status == "pending" and answer.kind == "plan_status" and answer.plan_id == nil,
    "a large plan_status answers pending: its payload is encoded over ticks")
  local most, ticks, out = 0, 0, nil
  while not out and ticks < 50 do
    game.tick, ticks = game.tick + 1, ticks + 1
    jobs.on_tick()
    most = math.max(most, storage.jobs.used)
    if storage.jobs.by_id[answer.job_id].status ~= "pending" then out = jobs.get({ job_id = answer.job_id }) end
  end
  plan.outcomes[121] = { step = 1, action = "walk_to", status = "completed" }
  check(out and out.job_status == "done" and out.result.plan_id == small.plan_id and #out.result.outcomes == 120
    and out[jobs.RAW_JSON].result:find('"plan_id":' .. small.plan_id, 1, true) ~= nil
    and ticks > 1 and most <= jobs.WORK_PER_TICK + jobs.ENCODE_NODES,
    string.format("get_job returns it whole after %d ticks of at most %d work items each", ticks, most))
  -- A running step's diagnostics hold the live task's own tables: the
  -- payload keeps a copy, so the task clearing a key while the reply is
  -- encoded leaves no hole in the JSON.
  plan.outcomes[121] = nil
  local supplied = { item = "iron-plate", taken = 5 }
  plan.current_task = { type = "get_items", _supply_result = supplied }
  local running = tasks.plan_status({ plan_id = small.plan_id })
  supplied.taken, supplied.item = nil, nil
  local encoded
  for _ = 1, 50 do
    game.tick = game.tick + 1
    jobs.on_tick()
    if storage.jobs.by_id[running.job_id].status ~= "pending" then encoded = jobs.get({ job_id = running.job_id }); break end
  end
  local json = encoded and encoded[jobs.RAW_JSON].result or ""
  check(running.job_status == "pending" and encoded and encoded.result.diagnostics.supply.supply_result.taken == 5
    and json:find('"supply_result":{"item":"iron-plate","taken":5}', 1, true) ~= nil and not json:find(":,", 1, true),
    "a running plan's diagnostics are copied when the reply is encoded over ticks: " .. json:sub(-240))
  plan.current_task = nil
  storage.tasks.queue, storage.jobs = {}, nil
end)()
-- Use the real shared craft readback with a native queue which cannot deliver.
-- A consumer's mark_wait goes through the same dispatcher as nested supply.
;(function()
  local real = assert(loadfile(here .. "/../../mod/agentic-companion/scripts/actions/craft.lua"))()
  craft.blocked, craft.reconcile = real.blocked, real.reconcile
  local old_tick = craft.tick
  body.get_item_count = function(name) return name == "gear" and 1 or inventory_count end
  craft.tick = function(task)
    task._craft = task._craft or { started = 2, product_names = { "gear" }, products_per_craft = { gear = 1 }, products_before = { gear = 0 } }
    real.mark_wait(); return nil
  end
  body.force = { recipes = { gear = { products = { { type = "item", name = "gear", amount = 1 } } },
    unrelated = { products = { { type = "item", name = "unrelated", amount = 1 } } } } }
  local function reset(progress)
    storage = { tasks = { next_id = 1, records = {}, queue = {} } }
    body.crafting_queue = { { recipe = "gear", count = 1 }, { recipe = "unrelated", count = 4 } }
    body.crafting_queue_size, body.crafting_queue_progress = 2, progress
    game.tick = game.tick + 1
  end
  reset(1.0333333333)
  local blocked = tasks.queue_plan({ steps = { { action = "craft_items", recipe = "gear", crafts = 2, wait_for_completion = true } } })
  local chained = tasks.queue_plan({ steps = { { action = "walk_to", x = 2, y = 0 } }, after_plan_id = blocked.plan_id })
  local recovery = tasks.queue_plan({ steps = { { action = "walk_to", x = 3, y = 0 } } })
  for _ = 1, 4 do game.tick = game.tick + 1; tasks.on_tick() end
  local failed = tasks.plan_status({ plan_id = blocked.plan_id })
  check(failed.status == "failed" and failed.outcomes[1].code == "CRAFT_OUTPUT_BLOCKED"
    and failed.outcomes[1].result.queue.entries[2].recipe == "unrelated"
    and tasks.plan_status({ plan_id = chained.plan_id }).status == "cancelled"
    and tasks.plan_status({ plan_id = recovery.plan_id }).status == "completed" and body.crafting_queue_size == 2,
    "a blocked crafting wait fails its predecessor chain, reports unrelated retained crafting and releases the FIFO")

  for _, ending in ipairs({ "cancel", "budget", "watchdog" }) do
    reset(0.5)
    local queued = tasks.queue_plan({ steps = { { action = "craft_items", recipe = "gear", crafts = 2, wait_for_completion = true } } })
    tasks.on_tick()
    if ending == "cancel" then tasks.cancel({ plan_id = queued.plan_id, origin = "cancel_plan/pilot" })
    elseif ending == "budget" then
      storage.tasks.active.started_tick = game.tick - 570 * 60
      game.tick = game.tick + 1; tasks.on_tick()
    else
      for _ = 1, 3720 do game.tick = game.tick + 1; tasks.on_tick() end
    end
    local terminal = tasks.plan_status({ plan_id = queued.plan_id })
    local row = terminal.outcomes[1]
    local result = row and row.result
    local code = ending == "budget" and "PLAN_BUDGET_EXCEEDED" or "STEP_STALLED"
    local expected_status = ending == "cancel" and "cancelled" or "failed"
    check(terminal.status == expected_status and (ending == "cancel" or row.code == code)
      and result and result.crafting and result.crafting.crafts_started == 2
      and result.crafting.products[1].carried_delta == 1 and body.get_item_count("gear") == 1
      and result.crafting.queue.retained and result.crafting.queue.entries[2].count == 4
      and body.crafting_queue_size == 2,
      ending .. " terminal reconciliation explicitly retains unrelated native crafting without refunds")
  end

  -- A capacity-ended nested wait must run its owning action's cleanup, just
  -- like the watchdog: an escape may have a picked-up outer entity to restore.
  local released = 0
  tasks.register_action("test_capacity_hold", { runner = {
    start = function() end,
    tick = function() real.mark_wait(); return nil end,
    cancelled = function(_, body_only)
      if body_only then released = released + 1 end
      return { restored = true }
    end,
  }, make_task = function() return {} end })
  for _, direct in ipairs({ false, true }) do
    reset(1.0333333333)
    local queued = direct and tasks.enqueue({ task = { type = "test_capacity_hold" } })
      or tasks.queue_plan({ steps = { { action = "test_capacity_hold" } } })
    tasks.on_tick()
    game.tick = game.tick + 1; tasks.on_tick()
    local outcome = direct and tasks.get({ task_id = queued.task_id }).outcome
      or tasks.plan_status({ plan_id = queued.plan_id }).outcomes[1].result
    check(outcome.code == "CRAFT_OUTPUT_BLOCKED" and outcome.cancelled.restored and body.crafting_queue_size == 2,
      "a capacity-ended " .. (direct and "direct task" or "plan step") .. " releases physical holds and reports restoration")
  end
  check(released == 2, "both dispatcher capacity paths invoke the owner cleanup exactly once")
  body.crafting_queue, body.crafting_queue_size, body.crafting_queue_progress = {}, 0, 0
  craft.tick = old_tick
end)()
-- Completed and partial physical transfers remain in upkeep's bounded
-- activity row after the plan's unfinished-target list becomes empty.
;(function()
  anchor_ref = "nauvis"
  local amount = 10
  local insert = package.loaded["scripts.actions.transfer"].insert
  local old_tick = insert.tick
  insert.tick = function(task)
      local moved = task.items.coal == 10 and amount or 0
      return { status = moved == 10 and "done" or moved > 0 and "partial" or "failed", outcome = {
        code = moved == 0 and "ZERO_PROGRESS" or moved < 10 and "PARTIAL_INSERT" or nil,
        total_inserted = moved,
        target = { name = "stone-furnace", position = task.target },
        transfers = { { item = "coal", requested = task.items.coal, inserted = moved, remainder = task.items.coal - moved,
          reason = moved < task.items.coal and "TARGET_CAPACITY" or nil } } } }
  end
  for _, moved in ipairs({ 10, 3 }) do
    amount = moved
    local queued = tasks.queue_plan({ source = "upkeep", steps = {
      { action = "insert_items", x = 10, y = 2, items = { coal = 10 } } } })
    game.tick = game.tick + 1; tasks.on_tick()
    for _ = 1, 90 do game.tick = game.tick + 1; tasks.on_tick() end
    local status = tasks.plan_status({ plan_id = queued.plan_id })
    local entries = tasks.activity_log({ limit = 64 }).entries
    local row = entries[#entries].upkeep.transfers[1]
    check(row and row.item == "coal" and row.amount == moved and row.requested == 10
      and row.step == 1 and row.source.kind == "body" and row.source.surface == "nauvis"
      and row.source.position.x == body.position.x and row.destination.surface == "nauvis"
      and row.destination.position.x == 10 and row.status == (moved == 10 and "completed" or "partial")
      and status.upkeep.transfers[1].amount == moved,
      "upkeep activity and plan readback preserve actual " .. moved .. "/10 transfer and both locations")
    if moved == 10 then check(#status.upkeep.unfinished_targets == 0,
      "successful completed upkeep transfers remain visible with no unfinished targets") end
  end
  amount = 3
  local interrupted = tasks.queue_plan({ source = "upkeep", steps = {
    { action = "insert_items", x = 10, y = 2, items = { coal = 10 } } } })
  game.tick = game.tick + 1; tasks.on_tick()
  check(storage.tasks.active and storage.tasks.active._recovery,
    "the partial upkeep insert has committed and is waiting for its retry")
  tasks.cancel({ all = true, origin = "test/owner-stop" })
  local stopped = tasks.plan_status({ plan_id = interrupted.plan_id })
  check(stopped.status == "cancelled" and stopped.upkeep.transfers[1].amount == 3
    and stopped.upkeep.transfers[1].requested == 10,
    "owner stop during recovery retains the actual first partial upkeep transfer")
  insert.tick = old_tick
end)()
os.exit(failures == 0 and 0 or 1)
