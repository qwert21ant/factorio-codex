-- start_research: queue a technology on the companion's force.
local companion = require("scripts.companion")
local registry = require("scripts.registry")

local M = {}
local queue_eta

local function id_filter(value)
  if type(value) == "string" then return value, nil end
  if type(value) ~= "table" or type(value.name) ~= "string" then return nil, nil end
  local filter = { name = value.name }
  if type(value.quality) == "string" then filter.quality = value.quality end
  if type(value.comparator) == "string" then filter.comparator = value.comparator end
  return value.name, filter
end

local function serializable_localised_string(value, depth, seen)
  local kind = type(value)
  if kind == "string" or kind == "number" or kind == "boolean" then return value end
  if kind ~= "table" or depth >= 20 or seen[value] then return nil end
  local length = #value
  for key in pairs(value) do
    if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > length then return nil end
  end
  local copy, next_seen = {}, {}
  for table_value in pairs(seen) do next_seen[table_value] = true end
  next_seen[value] = true
  for i = 1, length do
    copy[i] = serializable_localised_string(value[i], depth + 1, next_seen)
    if copy[i] == nil then return nil end
  end
  return copy
end

-- What completes a trigger technology, in the tools' words (progression_status).
local TRIGGER_HINTS = {
  ["create-space-platform"] = "create_platform, then launch_rocket the starter pack",
  ["build-entity"] = "build that entity (on a platform: as a ghost the hub builds)",
  ["mine-entity"] = "one mine step on that entity",
  ["craft-item"] = "craft it once",
}

local function research_trigger(technology)
  local ok, trigger = pcall(function() return technology.prototype.research_trigger end)
  if not ok or type(trigger) ~= "table" or type(trigger.type) ~= "string" then return nil end

  local record = { type = trigger.type }
  if trigger.type == "craft-item" then
    record.item, record.item_filter = id_filter(trigger.item)
    if type(trigger.count) == "number" then record.count = trigger.count end
  elseif trigger.type == "mine-entity" then
    if type(trigger.entity) == "string" then record.entity = trigger.entity end
  elseif trigger.type == "craft-fluid" then
    if type(trigger.fluid) == "string" then record.fluid = trigger.fluid end
    if type(trigger.amount) == "number" then record.amount = trigger.amount end
  elseif trigger.type == "send-item-to-orbit" then
    record.item, record.item_filter = id_filter(trigger.item)
  elseif trigger.type == "capture-spawner" then
    if type(trigger.entity) == "string" then record.entity = trigger.entity end
  elseif trigger.type == "build-entity" then
    record.entity, record.entity_filter = id_filter(trigger.entity)
  elseif trigger.type == "scripted" then
    record.trigger_description = serializable_localised_string(trigger.trigger_description, 0, {})
  end
  record.hint = TRIGGER_HINTS[trigger.type]
  if trigger.type == "craft-item" and (record.count or 1) > 1 then
    record.hint = string.format("craft %d of it", record.count)
  end
  return record
end

M.research_trigger = research_trigger

local function filter_action(filter)
  if not filter then return "" end
  if filter.quality then
    return " (quality " .. (filter.comparator or "=") .. " " .. filter.quality .. ")"
  end
  if filter.comparator then return " (quality comparator " .. filter.comparator .. ")" end
  return ""
end

local function trigger_action(trigger)
  local target = trigger.item or trigger.entity or trigger.fluid
  local quantity = trigger.count or trigger.amount
  local detail = ""
  if quantity and target then detail = " " .. tostring(quantity) .. " " .. target
  elseif target then detail = " " .. target end
  detail = detail .. filter_action(trigger.item_filter or trigger.entity_filter)
  if trigger.type == "scripted" and trigger.trigger_description then
    if type(trigger.trigger_description) == "string" then detail = " " .. trigger.trigger_description
    else detail = " described by progression_status" end
  end
  return trigger.type .. detail
end

M.trigger_action = trigger_action

-- Seconds one research unit takes a lab of speed 1: research_unit_energy is
-- in ticks (automation's 600 is 10 s). nil when the technology has none.
function M.unit_time_s(technology)
  local ok, ticks = pcall(function() return technology.research_unit_energy end)
  if not ok or type(ticks) ~= "number" then return nil end
  return ticks / 60
end

-- Default start_research {technology} or {technologies = [...]}: a list is queued
-- in its order, each name checked as a single one would be; it stops at the
-- first the game refuses and says which were queued.
-- mode="replace" requires technologies (0-7 distinct eligible names), checks
-- the complete order, then assigns the native queue, retaining native progress.
-- With origin, replacements retain one save-local receipt for safe retries.
-- With origin (the pilot's bridge applying the strategist's ledger research,
-- "ledger/r<revision>"), a list skips what is already researched or queued,
-- so a restated list adds only what is new, and each call is a row in
-- activity_log and the server log: {kind = "research", tick, origin,
-- technologies (queued), skipped, error}.
local MAX_TECHNOLOGIES = 7
local MAX_ORIGIN = 120
local queue_one
local log_event
-- tasks.log_event, set by control.lua (tasks requires more than research may).
function M.set_logger(logger) log_event = logger end

local bare = require("scripts.errors").plain

local function known(force, name)
  local ok, tech = pcall(function() return force.technologies[name] end)
  if not (ok and tech) then return false end
  if tech.researched then return true end
  for _, queued in ipairs(force.research_queue or {}) do
    if queued.name == name then return true end
  end
  return false
end

local function queue_state(force)
  local queue = {}
  for _, technology in ipairs(force.research_queue or {}) do queue[#queue + 1] = technology.name end
  return queue, force.current_research and force.current_research.name or false
end

local function same_list(a, b)
  if #a ~= #b then return false end
  for i, name in ipairs(a) do if name ~= b[i] then return false end end
  return true
end

-- The native setter silently drops ineligible entries. Check the entire
-- requested order before assigning it; prerequisites must already be done or
-- precede their dependent in this replacement, not merely in the old queue.
local function replace_queue(force, list)
  local earlier = {}
  for _, name in ipairs(list) do
    if type(name) ~= "string" or name == "" then error("replacement technologies must be non-empty names", 0) end
    if earlier[name] then error("duplicate replacement technology: " .. name, 0) end
    local tech = force.technologies[name]
    if not tech then error("unknown technology: " .. name, 0) end
    if tech.researched then error("already researched: " .. name, 0) end
    if not tech.enabled then error("technology is disabled: " .. name, 0) end
    local trigger = research_trigger(tech)
    if trigger then
      error("cannot queue trigger technology " .. name .. "; complete its in-game " .. trigger_action(trigger) .. " trigger", 0)
    end
    local missing = {}
    for prerequisite, value in pairs(tech.prerequisites) do
      if not value.researched and not earlier[prerequisite] then missing[#missing + 1] = prerequisite end
    end
    if #missing > 0 then
      table.sort(missing)
      error("can't replace research with " .. name .. " — prerequisites must be researched or earlier in the replacement: "
        .. table.concat(missing, ", "), 0)
    end
    earlier[name] = true
  end
  local before = queue_state(force)
  -- Native assignment saves suspended progress and resumes saved progress.
  -- Never write research_progress, saved_progress or researched here.
  if not same_list(before, list) then force.research_queue = list end
end

local function replacement(list, origin)
  local force = companion.require_present().force
  -- One durable receipt for the latest ledger replacement, on the same save
  -- line as its effect. A lost response must not replay after research moves
  -- on, even after activity_log's bounded history has been pruned.
  local receipt = storage.research_replacement
  local duplicate = origin and receipt and receipt.origin == origin and receipt.force == force.index
  if duplicate and not same_list(receipt.technologies, list) then
    error("research origin already used for a different replacement", 0)
  end
  if not duplicate then
    local ok, err = pcall(replace_queue, force, list)
    local queue, current = queue_state(force)
    receipt = { origin = origin, force = force.index, technologies = list, tick = game.tick,
      error = not ok and bare(err) or nil }
    if origin then
      storage.research_replacement = receipt
      if log_event then log_event({ kind = "research", tick = game.tick, origin = origin, mode = "replace",
        technologies = list, research_queue = queue, current_research = current,
        status = ok and "replaced" or "failed", error = receipt.error }) end
      if log then pcall(log, "[agentic-companion] research origin=" .. origin .. " mode=replace status="
        .. (ok and "replaced" or "failed") .. (receipt.error and (" error=" .. receipt.error) or "")) end
    end
  end
  if receipt.error then error(receipt.error, 0) end
  local queue, current = queue_state(force)
  return { replaced = true, mode = "replace", technologies = list, research_queue = queue,
    current_research = current, tick = receipt.tick, duplicate = duplicate and true or nil }
end

-- Queues list into out.technologies, skipping known ones into out.skipped.
local function queue_list(list, out, skip_known)
  for _, name in ipairs(list) do
    if skip_known and known(companion.require_present().force, name) then
      out.skipped[#out.skipped + 1] = name
    else
      local ok, err = pcall(queue_one, name)
      if not ok then
        error(string.format("%s%s", bare(err),
          #out.technologies > 0 and ("; queued before it: " .. table.concat(out.technologies, ", ")) or ""), 0)
      end
      out.technologies[#out.technologies + 1] = name
    end
  end
  local queue, current = queue_state(companion.require_present().force)
  return { queued = true, technologies = out.technologies, skipped = #out.skipped > 0 and out.skipped or nil,
    research_queue = queue, current_research = current }
end

function M.start_research(params)
  local origin = params.origin
  if origin ~= nil and (type(origin) ~= "string" or origin == "" or #origin > MAX_ORIGIN) then
    error("start_research origin names who asks, at most " .. MAX_ORIGIN .. " characters", 0)
  end
  local list = params.technologies
  if params.mode ~= nil and params.mode ~= "append" and params.mode ~= "replace" then
    error("start_research mode must be append or replace", 0)
  end
  if params.mode == "replace" then
    if params.technology ~= nil or type(list) ~= "table" or #list > MAX_TECHNOLOGIES then
      error("replacement requires technologies = 0-" .. MAX_TECHNOLOGIES .. " distinct names in queue order", 0)
    end
    for key in pairs(list) do
      if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > #list then
        error("replacement technologies must be an ordered list", 0)
      end
    end
    return replacement(list, origin)
  end
  if list == nil and origin == nil then return queue_one(params.technology) end
  if params.technology ~= nil or type(list) ~= "table" or #list < 1 or #list > MAX_TECHNOLOGIES then
    error("start_research takes technology or technologies = 1-" .. MAX_TECHNOLOGIES .. " names in queue order"
      .. (origin and "; with origin, technologies" or ""), 0)
  end
  local out = { technologies = {}, skipped = {} }
  if origin == nil then return queue_list(list, out, false) end
  local ok, result = pcall(queue_list, list, out, true)
  local reason = not ok and bare(result) or nil
  local row = { kind = "research", tick = game.tick, origin = origin, technologies = out.technologies,
    skipped = #out.skipped > 0 and out.skipped or nil, error = reason }
  if log_event then log_event(row) end
  if log then
    pcall(log, string.format("[agentic-companion] research origin=%s queued=%s skipped=%s%s", origin,
      table.concat(out.technologies, ","), table.concat(out.skipped, ","), reason and (" error=" .. reason) or ""))
  end
  if not ok then error(reason, 0) end
  return result
end

function queue_one(name)
  if type(name) ~= "string" or name == "" then
    error('start_research needs a technology name, e.g. {"technology": "logistics"}', 0)
  end

  local force = companion.require_present().force

  local ok, tech = pcall(function() return force.technologies[name] end)
  if not ok or not tech then
    error("unknown technology: " .. name, 0)
  end
  if tech.researched then
    error("already researched: " .. name, 0)
  end
  local requested_trigger = research_trigger(tech)
  if requested_trigger then
    error("cannot queue trigger technology " .. name .. "; complete its in-game "
      .. trigger_action(requested_trigger) .. " trigger, then call progression_status again", 0)
  end
  for _, queued in ipairs(force.research_queue) do
    if queued.name == name then
      error(name .. " is already in the research queue", 0)
    end
  end
  if not force.add_research(name) then
    -- Most common cause: an unresearched trigger-tech prerequisite (2.0 early
    -- techs unlock by doing things in the world, not in a lab). A technology
    -- queues behind its own queued prerequisites, so a queued one is named
    -- as queued, never as missing.
    local in_queue = {}
    for _, queued in ipairs(force.research_queue or {}) do in_queue[queued.name] = true end
    local missing = {}
    for prereq_name, prereq in pairs(tech.prerequisites) do
      if not prereq.researched then
        local trigger = research_trigger(prereq)
        missing[#missing + 1] = {
          name = prereq_name,
          message = in_queue[prereq_name] and (prereq_name .. " is queued")
            or trigger and (prereq_name .. " requires in-game trigger " .. trigger_action(trigger) .. " and cannot be queued")
            or (prereq_name .. " must be researched or queued"),
          queued = in_queue[prereq_name],
        }
      end
    end
    local unqueued = 0
    for _, entry in ipairs(missing) do if not entry.queued then unqueued = unqueued + 1 end end
    if unqueued > 0 then
      table.sort(missing, function(a, b) return a.name < b.name end)
      local messages = {}
      for _, entry in ipairs(missing) do messages[#messages + 1] = entry.message end
      error("can't queue " .. name .. " yet — prerequisites: " .. table.concat(messages, ", ")
        .. "; queue or research the missing ones ahead of it (a trigger one by its trigger), then retry", 0)
    end
    error("could not queue " .. name .. " — the game refused it"
      .. (#missing > 0 and " although its unresearched prerequisites are queued" or ""), 0)
  end

  local queue, current = queue_state(force)
  return { queued = true, technology = name, research_queue = queue, current_research = current }
end

-- The research queue's time at the current labs' speed: per technology in
-- queue order {name, seconds, cumulative_seconds}, its remaining units (the
-- first's live progress, a later one's saved progress) x unit_time_s / the
-- labs' summed progress rate (speed and each lab's productivity, the
-- registry's aggregate), one after another, as labs work only the first.
-- Arithmetic at today's speed, never a forecast of new labs; nil without
-- labs or a queue. A few reads per queued technology.
function queue_eta(force)
  local rate = registry.labs().progress_rate
  -- Float sums can keep a tiny positive leftover after the last lab goes.
  if not (rate and rate > 1e-9) then return nil end
  local rows, total = {}, 0
  for index, technology in ipairs(force.research_queue or {}) do
    local unit_time_s = M.unit_time_s(technology)
    local ok, count = pcall(function() return technology.research_unit_count end)
    if not (unit_time_s and ok and type(count) == "number") then break end
    local progress
    if index == 1 and force.current_research and force.current_research.name == technology.name then
      progress = force.research_progress or 0
    else
      local saved_ok, saved = pcall(function() return technology.saved_progress end)
      progress = saved_ok and type(saved) == "number" and saved or 0
    end
    local seconds = count * (1 - progress) * unit_time_s / rate
    total = total + seconds
    rows[#rows + 1] = { name = technology.name, seconds = math.ceil(seconds - 1e-6),
      cumulative_seconds = math.ceil(total - 1e-6) }
  end
  return #rows > 0 and rows or nil
end

-- A technology as progression_status lists it: prerequisites, science per
-- unit, unit count and time, the recipes it unlocks and its other modifiers.
local function technology_record(name, technology, prerequisites)
  table.sort(prerequisites)
  local science = {}
  local ok, ingredients = pcall(function() return technology.prototype.research_unit_ingredients end)
  if ok then
    for _, ingredient in ipairs(ingredients or {}) do
      science[#science + 1] = { name = ingredient.name, amount = ingredient.amount }
    end
    table.sort(science, function(a, b) return a.name < b.name end)
  end
  -- Every other effect is a modifier {type, modifier} in the prototype's
  -- order (laboratory-speed 0.2, worker-robot-speed ...), as the tech tree
  -- shows it; absent when there is none.
  local unlocks, modifiers = {}, {}
  local effects
  ok, effects = pcall(function() return technology.prototype.effects end)
  if ok then
    for _, effect in ipairs(effects or {}) do
      if effect.type == "unlock-recipe" then
        if effect.recipe then unlocks[#unlocks + 1] = effect.recipe end
      elseif type(effect.type) == "string" then
        local modifier = effect.modifier
        if type(modifier) ~= "number" and type(modifier) ~= "boolean" then modifier = nil end
        modifiers[#modifiers + 1] = { type = effect.type, modifier = modifier }
      end
    end
  end
  table.sort(unlocks)
  local record = { name = name, prerequisites = prerequisites, science_requirements = science, unlocks = unlocks,
    modifiers = #modifiers > 0 and modifiers or nil }
  ok, record.science_count = pcall(function() return technology.prototype.research_unit_count end)
  if not ok or type(record.science_count) ~= "number" then record.science_count = nil end
  record.unit_time_s = M.unit_time_s(technology.prototype)
  return record
end
M.technology_record = technology_record

function M.progression_status()
  local force = companion.require_present().force
  local researched, available, trigger_unlocks, enabled_recipes = {}, {}, {}, {}
  -- after_queued: technologies whose unresearched prerequisites are all in
  -- the research queue, so the game takes them now, behind those.
  local after_queued = {}
  local queued = {}
  for _, technology in ipairs(force.research_queue or {}) do queued[technology.name] = true end
  -- Whether every prerequisite is researched, or (behind) every unresearched
  -- one is queued, and their names. Only such a technology gets a record:
  -- reading every unresearched one's prototype tables made this read
  -- (run_snapshot's progression phase) a long frame.
  local function readiness(technology)
    local prerequisites, behind = {}, nil
    for prereq_name, prerequisite in pairs(technology.prerequisites or {}) do
      if not prerequisite.researched then
        if not queued[prereq_name] then return false end
        behind = behind or {}
        behind[#behind + 1] = prereq_name
      end
      prerequisites[#prerequisites + 1] = prereq_name
    end
    return true, prerequisites, behind
  end
  for name, technology in pairs(force.technologies) do
    if technology.researched then researched[#researched + 1] = name
    elseif technology.enabled then
      local ready, prerequisites, behind = readiness(technology)
      if ready and behind then
        -- A queued one is already in the queue; a trigger one never queues.
        if not queued[name] and not research_trigger(technology) then
          local record = technology_record(name, technology, prerequisites)
          table.sort(behind)
          record.queued_prerequisites = behind
          after_queued[#after_queued + 1] = record
        end
      elseif ready then
        local record = technology_record(name, technology, prerequisites)
        local trigger = research_trigger(technology)
        if trigger then
          record.trigger = trigger
          trigger_unlocks[#trigger_unlocks + 1] = record
        else
          available[#available + 1] = record
        end
      end
    end
  end
  table.sort(researched)
  table.sort(available, function(a, b) return a.name < b.name end)
  table.sort(trigger_unlocks, function(a, b) return a.name < b.name end)
  table.sort(after_queued, function(a, b) return a.name < b.name end)
  for name, recipe in pairs(force.recipes or {}) do
    if recipe.enabled then enabled_recipes[#enabled_recipes + 1] = name end
  end
  table.sort(enabled_recipes)
  local queue = {}
  for _, technology in ipairs(force.research_queue or {}) do queue[#queue + 1] = technology.name end
  return {
    force = force.name, current_research = force.current_research and force.current_research.name or nil,
    research_progress = force.research_progress or 0, research_queue = queue,
    queue_eta_seconds = queue_eta(force),
    researched = researched, available = available, trigger_unlocks = trigger_unlocks,
    queueable_after_queued = #after_queued > 0 and after_queued or nil,
    enabled_recipes = enabled_recipes,
  }
end

return M
