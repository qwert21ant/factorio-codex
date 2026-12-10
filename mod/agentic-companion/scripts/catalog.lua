-- Prototype search: which item, entity, recipe, fluid and technology names
-- the running game has, so a bot asks for a name instead of guessing it.
-- Reads only the prototype tables (a few thousand names, no surface work).
local M = {}

local SEARCH_MAX_LIMIT = 50
local SEARCH_DEFAULT_LIMIT = 20
local INCLUDE_MAX = 50
local SUGGEST_COUNT = 5

local KINDS = { "item", "entity", "recipe", "fluid", "technology" }
local KIND_SET = { any = true, item = true, entity = true, recipe = true, fluid = true, technology = true }

-- A query's words: lowercase runs of letters and digits ("Iron gear" and
-- "iron_gear" both give {"iron", "gear"}).
local function words(text)
  local out = {}
  for word in string.lower(text):gmatch("[%w]+") do out[#out + 1] = word end
  return out
end

local function hidden(proto)
  local ok, value = pcall(function() return proto.hidden end)
  return ok and value == true
end

-- Entities worth naming: what an item builds, and resources. Corpses,
-- explosions, projectiles and other effects are left out.
local function listed_entity(proto)
  if hidden(proto) then return false end
  local ok, kind = pcall(function() return proto.type end)
  if ok and kind == "resource" then return true end
  local ok_items, items = pcall(function() return proto.items_to_place_this end)
  return ok_items and type(items) == "table" and items[1] ~= nil
end

local function listed(kind, proto)
  if kind == "entity" then return listed_entity(proto) end
  return not hidden(proto)
end

local function table_of(kind)
  return prototypes[kind] or {}
end

-- {name = {kind, ...}} for every listed prototype of the asked kinds.
local function collect(kinds)
  local names, order = {}, {}
  for _, kind in ipairs(kinds) do
    for name, proto in pairs(table_of(kind)) do
      if listed(kind, proto) then
        if not names[name] then names[name] = {}; order[#order + 1] = name end
        local list = names[name]
        list[#list + 1] = kind
      end
    end
  end
  return names, order
end

-- A word is in a name as written, without a plural s ("furnaces" finds
-- stone-furnace), or, at seven letters or more, without its last two
-- ("assembler" finds assembling-machine-2).
local function has_word(name, word)
  if string.find(name, word, 1, true) then return true end
  if #word >= 4 and word:sub(-1) == "s" and string.find(name, word:sub(1, -2), 1, true) then return true end
  return #word >= 7 and string.find(name, word:sub(1, -3), 1, true) ~= nil
end

local function count_found(name, query_words)
  local found = 0
  for _, word in ipairs(query_words) do
    if has_word(name, word) then found = found + 1 end
  end
  return found
end

-- Matches for a query, best first: every word found, then (when nothing has
-- every word) names with the most words of three letters or more.
-- include: exact names found some other way (a localised title), kept when
-- the game has them.
local function rank(query, kinds, include)
  local query_words = words(query)
  local names, order = collect(kinds)
  local wanted = {}
  for _, name in ipairs(include or {}) do
    if type(name) == "string" and names[name] then wanted[name] = true end
  end
  local exact = string.lower(query):gsub("[%s_]+", "-")
  local full, partial = {}, {}
  for _, name in ipairs(order) do
    local found = count_found(name, query_words)
    if found == #query_words and found > 0 or wanted[name] then
      full[#full + 1] = { name = name, score = name == exact and 0 or 1 }
    elseif found > 0 then
      local long = 0
      for _, word in ipairs(query_words) do
        if #word >= 3 and has_word(name, word) then long = long + 1 end
      end
      if long > 0 then partial[#partial + 1] = { name = name, score = -long } end
    end
  end
  local function by_score(a, b)
    if a.score ~= b.score then return a.score < b.score end
    if #a.name ~= #b.name then return #a.name < #b.name end
    return a.name < b.name
  end
  table.sort(full, by_score)
  table.sort(partial, by_score)
  return full, partial, names
end

local function kinds_for(kind)
  if kind == nil or kind == "any" then return KINDS end
  return { kind }
end

--- search_prototypes {query, kind?, limit?, include?}
-- -> {query, matches = [{name, types}], total, partial?, truncated?}
function M.search_prototypes(params)
  local query = params.query
  if type(query) ~= "string" or #words(query) == 0 then
    error('search_prototypes requires query = "gear" (letters or digits)')
  end
  if #query > 64 then error("search_prototypes query is at most 64 characters") end
  local kind = params.kind or "any"
  if not KIND_SET[kind] then
    error("search_prototypes kind must be any, item, entity, recipe, fluid or technology")
  end
  local limit = tonumber(params.limit) or SEARCH_DEFAULT_LIMIT
  if limit < 1 or limit > SEARCH_MAX_LIMIT then
    error(string.format("search_prototypes limit is 1 to %d", SEARCH_MAX_LIMIT))
  end
  local include = params.include
  if include ~= nil and (type(include) ~= "table" or #include > INCLUDE_MAX) then
    error(string.format("search_prototypes include is a list of at most %d names", INCLUDE_MAX))
  end
  local full, partial, names = rank(query, kinds_for(kind), include)
  local rows = #full > 0 and full or partial
  local out = { query = query, matches = {}, total = #rows }
  for i = 1, math.min(limit, #rows) do
    out.matches[i] = { name = rows[i].name, types = names[rows[i].name] }
  end
  if #full == 0 and #partial > 0 then out.partial = true end
  if #rows > limit then out.truncated = true end
  return out
end

--- Up to five listed names close to one the game does not have.
function M.suggest(name)
  if type(name) ~= "string" or #words(name) == 0 then return nil end
  local full, partial = rank(name, KINDS)
  local rows = #full > 0 and full or partial
  local out = {}
  for i = 1, math.min(SUGGEST_COUNT, #rows) do out[i] = rows[i].name end
  return out[1] and out or nil
end

return M
