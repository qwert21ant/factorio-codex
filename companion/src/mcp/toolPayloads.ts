/** A surface a read names: a planet, "platform:<index>" or {platform}. */
type SurfaceRef = string | { platform: string | number };
const onSurface = (surface?: SurfaceRef) => surface === undefined ? {} : { surface };

export const toolPayloads = {
  target: ({ x, y, arrival_mode = "exact", arrival_radius = 1 }: { x: number; y: number; arrival_mode?: "exact" | "vicinity"; arrival_radius?: number }) => ({
    target: { x, y }, arrival_mode, arrival_radius,
  }),
  mine: ({ x, y, count, target_kind, allow_fluid_loss, expected_name, observed_tick }: { x: number; y: number; count?: number; target_kind?: "natural" | "owned"; allow_fluid_loss?: boolean; expected_name?: string; observed_tick?: number }) => ({ target: { x, y }, count, ...(target_kind ? { target_kind } : {}), ...(allow_fluid_loss ? { allow_fluid_loss: true } : {}), ...(expected_name ? { expected_name } : {}), ...(observed_tick === undefined ? {} : { observed_tick }) }),
  pickup: ({ x, y, item, count }: { x: number; y: number; item: string; count: number }) => ({ target: { x, y }, item, count }),
  craft: ({ recipe, crafts, wait_for_completion }: { recipe: string; crafts: number; wait_for_completion?: boolean }) => ({ recipe, count: crafts, ...(wait_for_completion === undefined ? {} : { wait_for_completion }) }),
  place: ({ x, y, name, direction, input_target, output_target, belt_to_ground_type, mirror, insert, auto_supply }: { x: number; y: number; name: string; direction?: number; input_target?: { x: number; y: number }; output_target?: { x: number; y: number }; belt_to_ground_type?: "input" | "output"; mirror?: boolean; insert?: Record<string, number>; auto_supply?: boolean }) => ({ item: name, position: { x, y }, direction, ...(input_target ? { input_target } : {}), ...(output_target ? { output_target } : {}), ...(belt_to_ground_type ? { belt_to_ground_type } : {}), ...(mirror === undefined ? {} : { mirror }), ...(insert ? { insert } : {}), ...(auto_supply === undefined ? {} : { auto_supply }) }),
  // One position, or several targets that each get the same items.
  insert: ({ x, y, targets, items: values, per_target, inventory, auto_supply }: { x?: number; y?: number; targets?: unknown; items?: Record<string, number>; per_target?: Record<string, number>; inventory?: string; auto_supply?: boolean }) => ({
    ...(targets === undefined ? { target: { x, y } } : { targets }), items: per_target ?? values,
    ...(inventory === undefined ? {} : { inventory }), ...(auto_supply === undefined ? {} : { auto_supply }) }),
  // Without inventory: the output (or a chest's contents), as before.
  extract: ({ x, y, items: values, inventory }: { x: number; y: number; items?: Record<string, number>; inventory?: string }) => ({
    target: { x, y }, ...(values === undefined ? { all: true } : { items: values }), ...(inventory === undefined ? {} : { inventory }) }),
  rotate: ({ x, y, direction }: { x: number; y: number; direction?: number }) => ({ target: { x, y }, direction }),
  inspect: (positions: Array<{ x: number; y: number }>, surface?: SurfaceRef, trace?: "up" | "down") => ({ targets: positions,
    ...onSurface(surface), ...(trace ? { trace } : {}) }),
  placement: ({ x, y, name, direction }: { x: number; y: number; name: string; direction?: number }) => ({ item: name, position: { x, y }, direction }),
  canPlace: (placements: Array<{ x: number; y: number; name: string; direction?: number }>, surface?: SurfaceRef) => ({
    placements: placements.map((placement) => toolPayloads.placement(placement)), ...onSurface(surface) }),
  buildPlan: (steps: Array<{ x: number; y: number; name: string; [key: string]: unknown }>, rest: Record<string, unknown>) => ({ ...rest, steps: steps.map(({ x, y, name, ...step }) => ({ ...step, item: name, position: { x, y } })) }),
  findPlacement: ({ item, preferred, radius, directions, limit, input_target, output_target, output_recipient_item, belt_to_ground_type, fluid, surface }: {
    item: string; preferred: { x: number; y: number }; radius: number; directions: number[]; limit: number;
    input_target?: { x: number; y: number }; output_target?: { x: number; y: number }; output_recipient_item?: string; belt_to_ground_type?: "input" | "output";
    fluid?: string; surface?: SurfaceRef;
  }) => ({ item, preferred, radius, directions, limit,
    ...(input_target ? { input_target } : {}), ...(output_target ? { output_target } : {}),
    ...(output_recipient_item ? { output_recipient_item } : {}),
    ...(belt_to_ground_type === undefined ? {} : { belt_to_ground_type }),
    ...(fluid === undefined ? {} : { fluid }), ...onSurface(surface) }),
  productionRequirements: ({ targets, technology, location, recipe_choices, flow_precision, planet, per_minute, fuel }: {
    targets?: Record<string, number>; technology?: string; location?: string;
    recipe_choices?: Record<string, string>; flow_precision?: string; planet?: string; per_minute?: boolean; fuel?: string;
  }) => ({ ...(targets ? { targets } : {}), ...(technology ? { technology } : {}),
    ...(location ? { location } : {}), ...(recipe_choices ? { recipe_choices } : {}),
    ...(flow_precision ? { flow_precision } : {}), ...(planet ? { planet } : {}),
    ...(per_minute ? { per_minute } : {}), ...(fuel ? { fuel } : {}) }),
  connectEntities: ({ kind, prototype, from, to, via, max_length, fluid, underground, joins, check_only }: { kind: "belt" | "pipe" | "power"; prototype: string; from: { x: number; y: number }; to: { x: number; y: number }; via?: Array<{ x: number; y: number }>; max_length: number; fluid?: string; underground?: string | false; joins?: boolean; check_only?: boolean }) => ({ kind, prototype, from, to, ...(via === undefined ? {} : { via }), max_length, ...(fluid === undefined ? {} : { fluid }), ...(underground === undefined ? {} : { underground }), ...(joins ? { joins: true } : {}), ...(check_only ? { check_only: true } : {}) }),
};

export function normalizeCanPlace(value: any, placements: Array<{ name: string; x: number; y: number; direction?: number }>): any {
  if (!value || !Array.isArray(value.results)) return value;
  return { ...value, results: value.results.map((entry: any, index: number) => {
    const requested = placements[index];
    if (!requested) return entry;
    return {
      ...entry,
      item: requested.name,
      position: entry?.position ?? { x: requested.x, y: requested.y },
      // The direction the game will build it facing (a direction_warning says when it differs).
      direction: typeof entry?.direction === "number" ? entry.direction : requested.direction ?? 0,
      ...(entry?.can_place === false && typeof entry.reason !== "string" ? { reason: "placement rejected by Factorio" } : {}),
      ...(entry?.output_lands_on === false ? { output_lands_on: null } : {}),
      ...(entry?.pickup_from === false ? { pickup_from: null } : {}),
      ...(entry?.overlaps_batch === undefined ? {} : { overlaps_batch: luaArray(entry.overlaps_batch) }),
    };
  }) };
}

export function luaArray(value: unknown): unknown[] {
  if (Array.isArray(value)) return value;
  if (value && typeof value === "object" && Object.keys(value).length === 0) return [];
  return value as unknown[];
}

// queue_plan/run_plan steps for one candidate: placements in build order, then
// the requested fuel into every burner inlet among them.
function placementPlanSteps(value: unknown, fuel?: Record<string, number>): any[] {
  const buildSteps: any[] = Array.isArray(value) ? value : [];
  const places = buildSteps.map((step) => ({
    action: "place_entity", x: step.x, y: step.y, name: step.name,
    ...(step.direction === undefined ? {} : { direction: step.direction }),
    ...(step.input_target ? { input_target: step.input_target } : {}),
    ...(step.output_target ? { output_target: step.output_target } : {}),
    ...(step.belt_to_ground_type ? { belt_to_ground_type: step.belt_to_ground_type } : {}),
  }));
  const fuelSteps = fuel && Object.keys(fuel).length > 0
    ? buildSteps.filter((step) => step.fuel_inlet === true).map((step) => ({ action: "insert_items", x: step.x, y: step.y, items: fuel }))
    : [];
  return [...places, ...fuelSteps];
}

export function normalizePlacementSearch(value: any, fuel?: Record<string, number>): any {
  if (!value || typeof value !== "object") return value;
  return { ...value, candidates: luaArray(value.candidates).map((candidate: any) => ({
    ...candidate,
    build_steps: luaArray(candidate?.build_steps),
    ...(Array.isArray(luaArray(candidate?.build_steps)) ? { plan_steps: placementPlanSteps(luaArray(candidate?.build_steps), fuel) } : {}),
    ...(candidate?.output_target === false ? { output_target: null } : {}),
    ...(candidate?.output_position === undefined ? {} : { output_precondition: {
      endpoint: candidate.output_position,
      state: candidate.output_target && candidate.output_target !== false ? "bound" : "unbound",
      recipient: candidate.output_target && candidate.output_target !== false ? candidate.output_target : null,
      requires_player_owned_target_before_placement: true,
    } }),
    ...(candidate?.fluid_connections === undefined ? {} : { fluid_connections: luaArray(candidate.fluid_connections) }),
    ...(candidate?.resource_coverage === undefined ? {} : { resource_coverage: luaArray(candidate.resource_coverage) }),
  })) };
}

export function normalizeMapSummary(value: any): any {
  if (!value || typeof value !== "object") return value;
  const factory = value.factory && typeof value.factory === "object" ? value.factory : undefined;
  const materialFlow = factory?.material_flow && typeof factory.material_flow === "object" ? factory.material_flow : undefined;
  const transfers = factory?.character_transfers && typeof factory.character_transfers === "object" ? factory.character_transfers : undefined;
  const flows = luaArray(factory?.force_flows);
  const normalizedFlows = Array.isArray(flows) ? flows.map((row: any) => ({
    ...row,
    ...(typeof row?.input_rate === "number" && Number.isFinite(row.input_rate)
      ? { produced_per_minute: row.input_rate } : {}),
    ...(typeof row?.output_rate === "number" && Number.isFinite(row.output_rate)
      ? { consumed_per_minute: row.output_rate } : {}),
  })) : flows;
  const sampleFlow = Array.isArray(normalizedFlows) ? normalizedFlows[0] : undefined;
  const drill = Array.isArray(factory?.groups) ? factory.groups.find((group: any) => group?.type === "mining-drill") : undefined;
  const rateSummary = sampleFlow ? `; sample ${sampleFlow.type} ${sampleFlow.name}: produced_per_minute=${sampleFlow.produced_per_minute ?? "unavailable"}, consumed_per_minute=${sampleFlow.consumed_per_minute ?? "unavailable"}` : "";
  // Player-parity sections named by `include`; Lua serializes an empty list as {}.
  const sections: Record<string, unknown> = {};
  for (const key of ["stockpiles", "sites", "patches", "problems", "force_flows_all"]) {
    if (value[key] !== undefined) sections[key] = luaArray(value[key]);
  }
  if (Array.isArray(sections.stockpiles)) sections.stockpiles = sections.stockpiles.map((row: any) =>
    row && typeof row === "object" ? { ...row, holders: luaArray(row.holders) } : row);
  // A status-count record; Lua serializes an empty one as [].
  if (Array.isArray(value.problems_by_status) && value.problems_by_status.length === 0) sections.problems_by_status = {};
  if (value.power && typeof value.power === "object") sections.power = { ...value.power, networks: powerRows(value.power.networks) };
  const capacitySummary = drill ? `; sample ${drill.entity}: theoretical_items_per_minute=${drill.theoretical_items_per_minute ?? "unavailable"} (${drill.capacity_state})` : "";
  return {
    ...value,
    resources: luaArray(value.resources),
    water_edges: luaArray(value.water_edges),
    factory_landmarks: luaArray(value.factory_landmarks),
    ...sections,
    ...(factory && (rateSummary || capacitySummary) ? { summary: `${value.summary ?? "factory summary"}${rateSummary}${capacitySummary}` } : {}),
    ...(factory ? { factory: {
      ...factory,
      groups: luaArray(factory.groups),
      force_flows: normalizedFlows,
      ...(materialFlow ? { material_flow: { ...materialFlow,
        nodes: luaArray(materialFlow.nodes), edges: luaArray(materialFlow.edges),
        components: luaArray(materialFlow.components), diagnostics: luaArray(materialFlow.diagnostics),
      } } : {}),
      ...(transfers ? { character_transfers: { ...transfers,
        inserted_items: luaArray(transfers.inserted_items), extracted_items: luaArray(transfers.extracted_items),
        target_actions: luaArray(transfers.target_actions), events: luaArray(transfers.events),
      } } : {}),
    } } : {}),
  };
}

// A Lua record serialized empty may arrive as [].
const record = (value: unknown) => Array.isArray(value) && value.length === 0 ? {} : value;

/** Feed facts (the inserters that drop into a starved or dry machine): its
 *  inserters, and each one's lanes and items, may arrive as {} when empty. */
function feedFacts(feed: any): any {
  if (!feed || typeof feed !== "object") return feed;
  return { ...feed, inserters: luaArray(feed.inserters ?? []).map((row: any) => row && typeof row === "object" ? { ...row,
    ...(row.lanes === undefined ? {} : { lanes: luaArray(row.lanes).map((lane) => luaArray(lane)) }),
    ...(row.items === undefined ? {} : { items: luaArray(row.items) }) } : row) };
}
/** A line or problem row with its feed facts (and a degraded member's). */
export function withFeedFacts(row: any): any {
  if (!row || typeof row !== "object") return row;
  return { ...row, ...(row.feed === undefined ? {} : { feed: feedFacts(row.feed) }),
    ...(row.degraded?.feed === undefined ? {} : { degraded: { ...row.degraded, feed: feedFacts(row.degraded.feed) } }) };
}

/** Power rows (factory_status power, map_summary include power); accumulators
 *  is null on a network without any. */
function powerRows(value: unknown): unknown {
  const rows = luaArray(value);
  return Array.isArray(rows) ? rows.map((row: any) => row && typeof row === "object" ? { ...row,
    sources: luaArray(row.sources ?? []), accumulators: row.accumulators ?? null,
    ...(row.add_to_cover === undefined ? {} : { add_to_cover: record(row.add_to_cover) }) } : row) : rows;
}

function upkeepSelection(value: any): any {
  if (!value || typeof value !== "object" || !value.refuel) return value;
  return { ...value, refuel: { ...value.refuel,
    candidates: luaArray(value.refuel.candidates), selected: luaArray(value.refuel.selected) } };
}
function upkeepReadback(value: any): any {
  return value && typeof value === "object"
    ? { ...value, unfinished_targets: luaArray(value.unfinished_targets),
      ...(value.transfers === undefined ? {} : { transfers: luaArray(value.transfers) }) } : value;
}
export function normalizeFactoryStatus(value: any): any {
  if (!value || typeof value !== "object") return value;
  const out: Record<string, unknown> = { ...value };
  for (const key of ["lines", "problems", "patches"]) if (value[key] !== undefined) out[key] = luaArray(value[key]);
  for (const key of ["lines", "problems"]) if (Array.isArray(out[key])) out[key] = (out[key] as unknown[]).map(withFeedFacts);
  if (value.power !== undefined) out.power = powerRows(value.power);
  if (value.logistics && typeof value.logistics === "object") out.logistics = { ...value.logistics,
    networks: luaArray(value.logistics.networks ?? []).map((network: any) => network && typeof network === "object"
      ? { ...network, coverage: luaArray(network.coverage ?? []), contents: luaArray(network.contents ?? []) } : network) };
  if (value.stock !== undefined) out.stock = luaArray(value.stock).map((row: any) =>
    row && typeof row === "object" ? { ...row, holders: luaArray(row.holders) } : row);
  if (value.research && typeof value.research === "object") out.research = { ...value.research,
    available: luaArray(value.research.available),
    ...(value.research.queue === undefined ? {} : { queue: luaArray(value.research.queue) }),
    ...(value.research.labs?.starved_at === undefined ? {} : { labs: { ...value.research.labs,
      starved_at: Object.fromEntries(Object.entries(record(value.research.labs.starved_at) as Record<string, unknown>)
        .map(([pack, at]) => [pack, luaArray(at)])) } }) };
  if (value.body && typeof value.body === "object") out.body = { ...value.body, inventory_summary: record(value.body.inventory_summary),
    ...(value.body.upkeep_selection === undefined ? {} : { upkeep_selection: upkeepSelection(value.body.upkeep_selection) }) };
  if (value.platforms !== undefined) out.platforms = platformRows(value.platforms);
  if (value.elsewhere !== undefined) out.elsewhere = luaArray(value.elsewhere).map((row: any) =>
    row && typeof row === "object" ? { ...row, top_problems: luaArray(row.top_problems ?? []) } : row);
  if (value.unlocked_locations !== undefined) out.unlocked_locations = luaArray(value.unlocked_locations);
  if (value.alerts !== undefined) out.alerts = luaArray(value.alerts);
  if (value.unread_sections !== undefined) out.unread_sections = luaArray(value.unread_sections);
  // The game's alerts could not be read: null, never an empty list.
  if (typeof value.alerts_unavailable === "string") out.alerts = null;
  return out;
}

/** Logistic sections read back (set_requests, a platform hub's requests). */
function requestSections(value: unknown): unknown {
  const sections = luaArray(value ?? []);
  return Array.isArray(sections) ? sections.map((section: any) => section && typeof section === "object"
    ? { ...section, items: luaArray(section.items ?? []) } : section) : sections;
}

/** configure_entity's outcome: changed fields, notes and filter lists. */
export function normalizeConfigured(value: any): any {
  if (!value || typeof value !== "object") return value;
  const settings = value.settings && typeof value.settings === "object" ? { ...value.settings } : value.settings;
  for (const group of ["inserter", "collector"]) if (settings?.[group]?.filters !== undefined)
    settings[group] = { ...settings[group], filters: luaArray(settings[group].filters) };
  return { ...value, settings, changed: luaArray(value.changed ?? []),
    ...(value.notes === undefined ? {} : { notes: luaArray(value.notes) }) };
}

export function normalizeRequests(value: any): any {
  return value && typeof value === "object" ? { ...value, sections: requestSections(value.sections) } : value;
}

/** set_watch and clear_watch: the role's watches (and the ids cleared) as
 *  arrays, also when Lua sent an empty table. */
export function normalizeWatches(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value, watches: luaArray(value.watches ?? []), ...(value.cleared !== undefined ? { cleared: luaArray(value.cleared) } : {}) };
}

/** A platform's schedule: the stop it heads for and its records, each with
 *  its wait conditions in full detail. */
function schedule(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value, records: luaArray(value.records ?? []).map((row: any) => row?.wait_conditions !== undefined
    ? { ...row, wait_conditions: luaArray(row.wait_conditions) } : row) };
}
/** A platform's last trip: lost is a list. */
function trip(value: any): any {
  return value && typeof value === "object" ? { ...value, lost: luaArray(value.lost ?? []) } : value;
}
/** One compact platform row: its schedule's records and its trip's losses are lists. */
function platformRow(row: any): any {
  return row && typeof row === "object" ? { ...row,
    ...(row.schedule !== undefined ? { schedule: schedule(row.schedule) } : {}),
    ...(row.trip !== undefined ? { trip: trip(row.trip) } : {}) } : row;
}
/** Compact platform rows (platform_status, factory_status.platforms). */
function platformRows(value: unknown): unknown {
  const rows = luaArray(value);
  return Array.isArray(rows) ? rows.map(platformRow) : rows;
}

/** set_platform_route's outcome: the schedule as the game kept it. */
export function normalizeRoute(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value, changed: luaArray(value.changed ?? []), ...(value.schedule === undefined ? {} : { schedule: schedule(value.schedule) }) };
}

/** platform_status: compact rows, or one platform's full screen. */
export function normalizePlatformStatus(value: any): any {
  if (!value || typeof value !== "object") return value;
  const out: Record<string, unknown> = { ...value };
  if (value.platforms !== undefined) out.platforms = platformRows(value.platforms);
  if (value.platform !== undefined) out.platform = platformRow(value.platform);
  if (value.schedule !== undefined) out.schedule = schedule(value.schedule);
  if (value.foundation && typeof value.foundation === "object") out.foundation = { ...value.foundation, rows: luaArray(value.foundation.rows ?? []) };
  if (value.hub && typeof value.hub === "object") out.hub = { ...value.hub,
    inventory: luaArray(value.hub.inventory ?? []), trash: luaArray(value.hub.trash ?? []) };
  if (value.requests !== undefined) out.requests = requestSections(value.requests);
  if (value.entities !== undefined) out.entities = luaArray(value.entities).map((entity: any) =>
    entity?.filters !== undefined ? { ...entity, filters: luaArray(entity.filters) } : entity);
  if (value.ghosts && typeof value.ghosts === "object") out.ghosts = { ...value.ghosts, missing: luaArray(value.ghosts.missing ?? []) };
  if (value.thrusters && typeof value.thrusters === "object") out.thrusters = { ...value.thrusters, by_name: luaArray(value.thrusters.by_name ?? []) };
  if (value.turrets !== undefined) out.turrets = luaArray(value.turrets).map((row: any) =>
    row?.ammo !== undefined ? { ...row, ammo: luaArray(row.ammo) } : row);
  if (value.trip !== undefined) out.trip = trip(value.trip);
  return out;
}

export function normalizeActivityLog(value: any): any {
  return value && typeof value === "object" ? { ...value, entries: luaArray(value.entries ?? []).map((row: any) =>
    row?.upkeep === undefined ? row : { ...row, upkeep: upkeepReadback(row.upkeep) }),
    ...(value.changes && typeof value.changes === "object" ? { changes: { ...value.changes, rows: luaArray(value.changes.rows ?? []) } } : {}) } : value;
}

/** Where each raw material is gathered, per planet, what nothing gathers and
 *  the surface-limited recipes: empty Lua tables are lists or records. An
 *  expansion carries them at the top level; technology and location modes
 *  inside deterministic_requirements. */
function rootFields(value: any): any {
  return {
    ...(value.roots === undefined ? {} : { roots: Object.fromEntries(Object.entries(record(value.roots) as Record<string, unknown>)
      .map(([name, list]) => [name, luaArray(list)])) }),
    ...(value.unobtainable === undefined ? {} : { unobtainable: luaArray(value.unobtainable) }),
    ...(value.surface_limited === undefined ? {} : { surface_limited: luaArray(value.surface_limited).map((row: any) =>
      row && typeof row === "object" ? { ...row, planets: luaArray(row.planets ?? []) } : row) }),
  };
}

export function normalizeProductionRequirements(value: any): any {
  if (!value || typeof value !== "object") return value;
  const deterministic = value.deterministic_requirements && typeof value.deterministic_requirements === "object"
    ? { ...value.deterministic_requirements, nodes: luaArray(value.deterministic_requirements.nodes),
      ambiguities: luaArray(value.deterministic_requirements.ambiguities),
      variable_operating_requirements: luaArray(value.deterministic_requirements.variable_operating_requirements),
      ...rootFields(value.deterministic_requirements) }
    : undefined;
  const rates = value.rates && typeof value.rates === "object"
    ? { ...value.rates, stages: luaArray(value.rates.stages).map((stage: any) => ({ ...stage, machines: luaArray(stage.machines) })),
      raw: luaArray(value.rates.raw).map((row: any) => ({ ...row, drills: luaArray(row.drills) })), belts: luaArray(value.rates.belts) }
    : undefined;
  return { ...value, ...(value.nodes === undefined && rates ? {} : { nodes: luaArray(value.nodes) }),
    ...(rates ? { rates } : {}),
    ...(deterministic ? { deterministic_requirements: deterministic } : {}),
    missing_technologies: luaArray(value.missing_technologies),
    trigger_conditions: luaArray(value.trigger_conditions),
    force_flows: luaArray(value.force_flows),
    ambiguities: luaArray(value.ambiguities),
    variable_operating_requirements: luaArray(value.variable_operating_requirements),
    ...rootFields(value),
  };
}

export function normalizePhysicalRoute(value: any): any {
  if (!value || typeof value !== "object") return value;
  // A failed route (failure: the typed code and its facts) has no steps.
  return normalizeBeltJoins({ ...value, ...(value.steps === undefined ? {} : { steps: luaArray(value.steps) }),
    ...(value.via === undefined ? {} : { via: luaArray(value.via) }),
    ...(value.fluid_segments === undefined ? {} : { fluid_segments: luaArray(value.fluid_segments) }) });
}

// A dry run's belt_joins rows as JSON lists, with null where the mod leaves
// a lane's adds or mixes unknown (Lua has no null).
export function normalizeBeltJoins(value: any): any {
  if (!value || typeof value !== "object") return value;
  if (value.supply_route_estimate !== undefined) {
    const estimate = value.supply_route_estimate;
    value = { ...value, supply_route_estimate: { ...estimate,
      assumptions: luaArray(estimate.assumptions ?? []),
      steps: luaArray(estimate.steps ?? []).map((row: any) => ({ ...row,
        items: luaArray(row.items ?? []), unavailable: luaArray(row.unavailable ?? []) })) } };
  }
  if (value.belt_joins === undefined) return value;
  return { ...value, belt_joins: luaArray(value.belt_joins).map((row: any) => ({ ...row,
    lanes: luaArray(row?.lanes).map((lane: any) => ({ ...lane, items: luaArray(lane?.items ?? []),
      adds: lane?.adds === undefined ? null : luaArray(lane.adds), mixes: lane?.mixes ?? null })) })) };
}

/** Belt lanes, an inserter's hand and a belt trace: empty Lua tables are
 *  empty objects or lists, and false (nothing held) is null. */
function normalizeBeltReads(entity: any): any {
  const lanePair = (lanes: any, each: (lane: any) => any) => lanes && typeof lanes === "object"
    ? { left: each(lanes.left ?? {}), right: each(lanes.right ?? {}) } : lanes;
  const source = (row: any) => !row || typeof row !== "object" ? row : { ...row,
    ...(row.items !== undefined ? { items: record(row.items) } : {}), ...(row.adds !== undefined ? { adds: luaArray(row.adds) } : {}),
    ...(row.holding === false ? { holding: null } : {}) };
  let out = entity;
  if (out.holding === false) out = { ...out, holding: null };
  if (out.lanes !== undefined) out = { ...out, lanes: lanePair(out.lanes, record) };
  if (out.trace && typeof out.trace === "object" && out.trace.lanes !== undefined) out = { ...out, trace: { ...out.trace,
    lanes: lanePair(out.trace.lanes, (lane: any) => ({ ...lane, items: record(lane.items ?? {}), first_seen: record(lane.first_seen ?? {}),
      sources: luaArray(lane.sources ?? []).map(source) })) } };
  return out;
}

export function normalizeInspection(value: any): any {
  if (!value || !Array.isArray(value.entities)) return value;
  return { ...value, entities: value.entities.map((entity: any) => {
    if (!entity || entity.error) return entity;
    if (entity.drop_target === false) entity = { ...entity, drop_target: null };
    entity = normalizeBeltReads(entity);
    // Contents by inventory role; an empty one is a Lua empty table.
    if (entity.inventories && typeof entity.inventories === "object") entity = { ...entity,
      inventories: Object.fromEntries(Object.entries(entity.inventories).map(([role, contents]) => [role, record(contents)])) };
    for (const group of ["inserter", "collector"]) if (entity.settings?.[group]?.filters !== undefined) entity = { ...entity, settings: { ...entity.settings,
      [group]: { ...entity.settings[group], filters: luaArray(entity.settings[group].filters) } } };
    if (entity.fluid_connections !== undefined) entity = { ...entity,
      fluid_connections: luaArray(entity.fluid_connections).map((connection: any) => connection?.connected_target === false
        ? { ...connection, connected_target: null } : connection) };
    // A silo's rocket cargo and a landing pad's stock and requests (lists).
    if (entity.silo && typeof entity.silo === "object") entity = { ...entity, silo: { ...entity.silo, cargo: luaArray(entity.silo.cargo ?? []) } };
    if (entity.landing_pad && typeof entity.landing_pad === "object") entity = { ...entity, landing_pad: { ...entity.landing_pad,
      inventory: luaArray(entity.landing_pad.inventory ?? []), requests: requestSections(entity.landing_pad.requests) } };
    const hasElectricalMarker = entity.electrical !== undefined || entity.electric_network_id !== undefined
      || entity.electric_buffer_capacity !== undefined || entity.electric_demand !== undefined
      || entity.electric_satisfaction !== undefined || entity.connected_poles !== undefined;
    if (!hasElectricalMarker) return entity;
    const electrical = entity.electrical ?? {
      network_id: entity.electric_network_id,
      energy: entity.energy,
      buffer_capacity: entity.electric_buffer_capacity,
      demand: entity.electric_demand,
      satisfaction: entity.electric_satisfaction,
      connected_poles: entity.connected_poles,
    };
    const populated = Object.fromEntries(Object.entries(electrical).filter(([, item]) => item !== undefined));
    return Object.keys(populated).length > 0 ? { ...entity, electrical: populated } : entity;
  }) };
}

export function normalizePlanDiagnostics(value: any): any {
  if (!value || typeof value !== "object") return value;
  const active = value.diagnostics && typeof value.diagnostics === "object" ? value.diagnostics : undefined;
  const route = active?.route ? [{
    action: active.action,
    status: active.route.phase,
    detail: active.route.failure ?? `native path ${active.route.phase ?? "active"}`,
    retries: active.route.retries,
    request_tick: active.route.request_tick,
    last_progress_tick: active.route.last_progress_tick,
  }] : [];
  if (Array.isArray(value.outcomes)) route.push(...value.outcomes
    .filter((outcome: any) => outcome?.status === "failed" || outcome?.status === "cancelled")
    .map((outcome: any) => ({ step: outcome.step, action: outcome.action, detail: outcome.error ?? outcome.result ?? outcome.status })));
  const entities = Array.isArray(value.observation?.entities) ? value.observation.entities : [];
  const machines = entities
    .filter((entity: any) => entity?.status && !["working", "normal"].includes(entity.status))
    .map((entity: any) => ({ entity: entity.name, position: entity.position, status: entity.status, detail: `machine status: ${entity.status}` }));
  if (active?.machine) machines.unshift({
    position: active.machine.position,
    status: "active_target",
    detail: `active ${active.action ?? "plan"} target`,
  });
  const inspections = Array.isArray(value.outcomes) ? value.outcomes
    .filter((outcome: any) => outcome?.action === "inspect_entities" && typeof outcome?.result?.tick === "number")
    .map((outcome: any) => ({ step: outcome.step, inspection_tick: outcome.result.tick,
      entities: luaArray(outcome.result.entities), omitted_entities: outcome.result.omitted_entities ?? 0 })) : [];
  const auditTicks = inspections.map((entry: any) => entry.inspection_tick);
  const physicalAudit = inspections.length > 0 ? {
    audit_id: typeof value.plan_id === "number" ? `plan-${value.plan_id}` : "run-plan",
    start_tick: Math.min(...auditTicks), end_tick: Math.max(...auditTicks),
    snapshot_skew_ticks: Math.max(...auditTicks) - Math.min(...auditTicks), clusters: inspections,
    partial: value.status !== "completed" || inspections.some((entry: any) => entry.omitted_entities > 0),
    evidence_class: "time_skewed_physical_tour",
    semantics: "ordinary movement followed by local inspection; snapshots are not simultaneous",
  } : undefined;
  return {
    ...value,
    ...(value.upkeep === undefined ? {} : { upkeep: upkeepReadback(value.upkeep) }),
    ...(value.upkeep_selection === undefined ? {} : { upkeep_selection: upkeepSelection(value.upkeep_selection) }),
    ...(value.transitions === undefined ? {} : { transitions: luaArray(value.transitions) }),
    // The active step's supply and hand-crafting state (mod 0.37 on), as sent.
    diagnostics: { route, machines, ...(active?.supply !== undefined ? { supply: active.supply } : {}),
      ...(active?.crafting !== undefined ? { crafting: active.crafting } : {}),
      // A travel step: its phase, deadline_tick and the platform's facts (mod 0.38 on).
      ...(active?.travel !== undefined ? { travel: active.travel } : {}) },
    ...(physicalAudit ? { physical_audit: physicalAudit } : {}),
  };
}

export const FIFO_IDLE_HINT = "body idle: queue bounded work before further reads";
/** Roles that only read (strategist, advisor) queue no work: their idle
 *  wording is a fact, never a cue to act. */
export const readsOnly = (role?: string) => role === "strategist" || role === "advisor";
export const fifoIdleFact = (seconds: number) => `FIFO empty and body idle for ${seconds} s`;
export const FIFO_IDLE_HINT_SECONDS = 30;
export const FIFO_HUMAN_HINT = "human control: the body is held and plans stay queued in order; this is neither idleness nor failure";
export interface FifoState { active_plan_id: number | null; queue_depth: number | null; idle_seconds: number | null;
  human_control?: boolean; human_idle_ticks?: number; hint?: string;
  /** The emergency stop's tick while it keeps upkeep off (until a plan finishes). */
  upkeep_off_since_tick?: number;
  /** The latest upkeep pass skipped steps for these items: the full body could not fetch them. */
  upkeep_skipped?: { tick: number; items: string[]; free_slots?: number };
  /** Where the body is: {state, surface_ref, platform_name?}. */
  body?: { state: string; surface_ref?: string; platform_name?: string };
  /** Item totals the queued plans take, and what of them carried and stocked items do not cover (largest few). */
  queued_demand?: Record<string, number>; omitted_queued_demand?: number;
  short_by?: Record<string, number>; omitted_short_by?: number }

// An {item: count} map and its omitted count, as sent when present.
function itemTotals(fifo: Record<string, unknown>, key: "queued_demand" | "short_by"): Partial<FifoState> {
  const map = fifo[key];
  if (!map || typeof map !== "object" || Array.isArray(map)) return {};
  const omitted = fifo[`omitted_${key}`];
  return { [key]: map as Record<string, number>,
    ...(typeof omitted === "number" ? { [`omitted_${key}`]: omitted } : {}) };
}

// The upkeep pass's skip for a full body, as sent when well formed (Lua sends
// an empty items table as an object).
function upkeepSkipped(value: unknown): Partial<FifoState> {
  if (!value || typeof value !== "object" || Array.isArray(value)) return {};
  const row = value as { tick?: unknown; items?: unknown; free_slots?: unknown };
  if (typeof row.tick !== "number" || !Array.isArray(row.items) || row.items.length === 0) return {};
  const items = row.items.filter((item): item is string => typeof item === "string");
  return { upkeep_skipped: { tick: row.tick, items, ...(typeof row.free_slots === "number" ? { free_slots: row.free_slots } : {}) } };
}

// Lua omits nil fields; every read result states all three, plus the idle hint
// (for a reading role, the idle fact). A human hold is reported as sent and
// replaces the idle hint: a parked FIFO is not idle.
export function normalizeFifo(value: unknown, role?: string): FifoState | undefined {
  if (!value || typeof value !== "object" || Array.isArray(value)) return undefined;
  const fifo = value as Record<string, unknown>;
  const number = (field: unknown) => typeof field === "number" && Number.isFinite(field) ? field : null;
  const idle = number(fifo.idle_seconds);
  const held = fifo.human_control === true;
  const humanIdle = number(fifo.human_idle_ticks);
  const upkeepOff = number(fifo.upkeep_off_since_tick);
  return { active_plan_id: number(fifo.active_plan_id), queue_depth: number(fifo.queue_depth), idle_seconds: idle,
    ...(typeof fifo.human_control === "boolean" ? { human_control: held } : {}),
    ...(humanIdle !== null ? { human_idle_ticks: humanIdle } : {}),
    ...(upkeepOff !== null ? { upkeep_off_since_tick: upkeepOff } : {}),
    ...upkeepSkipped(fifo.upkeep_skipped),
    ...(fifo.body && typeof fifo.body === "object" && !Array.isArray(fifo.body) ? { body: fifo.body as FifoState["body"] } : {}),
    ...itemTotals(fifo, "queued_demand"), ...itemTotals(fifo, "short_by"),
    ...(held ? { hint: FIFO_HUMAN_HINT } : idle !== null && idle > FIFO_IDLE_HINT_SECONDS
      ? { hint: readsOnly(role) ? fifoIdleFact(idle) : FIFO_IDLE_HINT } : {}) };
}

// The body idled while the caller reasoned; say so where the pilot looks next.
export function queuedPlanSummary(queued: { plan_id: number; body_idle_ticks?: number; human_control?: boolean }): string {
  if (queued.human_control) return `queued plan ${queued.plan_id}; a human holds the body, so it starts in order once they are idle`;
  const idle = Math.floor((queued.body_idle_ticks ?? 0) / 60);
  return idle >= 10
    ? `queued plan ${queued.plan_id}; the body sat idle ${idle} s before it: queue work that outlasts your next decision and keep a successor queued`
    : `queued plan ${queued.plan_id}`;
}

// A finished plan that leaves the FIFO empty idles the body until the next
// queue_plan; say so before the caller starts reading or reasoning.
export function planStatusSummary(value: { status: string; fifo_empty?: boolean; human_control?: boolean }, terminal: boolean): string {
  const held = value.human_control ? "; a human hold delayed this plan (not a failure): re-observe before relying on earlier positions" : "";
  return terminal && value.fifo_empty
    ? `${value.status}; the FIFO is empty and the body is idle${held}`
    : `${value.status}${held}`;
}

// Lua writes an empty table as {} or []: lists become arrays, maps objects.
function luaObject(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : {};
}
function lanes(value: any) {
  return value && typeof value === "object" ? { left: luaObject(value.left), right: luaObject(value.right) } : value;
}

/** belt_graph: nodes, edges and the rows around them as arrays; lane maps as objects. */
export function normalizeBeltGraph(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value,
    nodes: luaArray(value.nodes ?? []).map((node: any) => node?.lanes ? { ...node, lanes: lanes(node.lanes) } : node),
    edges: luaArray(value.edges ?? []), sources: luaArray(value.sources ?? []), consumers: luaArray(value.consumers ?? []),
    ends: luaArray(value.ends ?? []), heads: luaArray(value.heads ?? []),
    ...(value.exits === undefined ? {} : { exits: luaArray(value.exits) }) };
}

/** power_graph: poles with their wire lists, networks and unpowered consumers as arrays. */
export function normalizePowerGraph(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value,
    poles: luaArray(value.poles ?? []).map((pole: any) => ({ ...pole, wires: luaArray(pole?.wires ?? []) })),
    networks: luaArray(value.networks ?? []).map((net: any) => net?.generators === undefined ? net : { ...net, generators: luaObject(net.generators) }),
    ...(value.unpowered === undefined ? {} : { unpowered: luaArray(value.unpowered) }),
    ...(value.not_found === undefined ? {} : { not_found: luaArray(value.not_found) }) };
}

/** power_removal: every list as an array, losing_by_name as an object. */
export function normalizePowerRemoval(value: any): any {
  if (!value || typeof value !== "object") return value;
  const list = (key: string) => value[key] === undefined ? {} : { [key]: luaArray(value[key]) };
  return { ...value, ...list("removed"), ...list("not_found"), ...list("pieces"), ...list("cut_off_poles"),
    ...list("consumers_losing_power"), ...list("consumers_maybe_losing_power"),
    networks_before: luaArray(value.networks_before ?? []).map((net: any) => net?.generators === undefined ? net : { ...net, generators: luaObject(net.generators) }),
    losing_by_name: luaObject(value.losing_by_name) };
}

/** map_render: lines, machines, layers and runs as arrays; the legend and name counts as objects. */
export function normalizeMapRender(value: any): any {
  if (!value || typeof value !== "object") return value;
  const terrain = value.terrain && typeof value.terrain === "object" ? { ...value.terrain,
    liquid: { ...value.terrain.liquid, names: luaObject(value.terrain.liquid?.names), runs: luaArray(value.terrain.liquid?.runs ?? []) },
    cliffs: { ...value.terrain.cliffs, positions: luaArray(value.terrain.cliffs?.positions ?? []) } } : undefined;
  return { ...value, lines: luaArray(value.lines ?? []), machines: luaArray(value.machines ?? []), legend: luaObject(value.legend),
    ...(value.layers === undefined ? {} : { layers: luaArray(value.layers) }),
    ...(value.resources === undefined ? {} : { resources: luaArray(value.resources).map((row: any) =>
      ({ ...row, runs: luaArray(row?.runs ?? []).map((run: any) => ({ ...run, amounts: luaArray(run?.amounts ?? []) })) })) }),
    ...(terrain === undefined ? {} : { terrain }) };
}

/** power_history: networks as an array. */
export function normalizePowerHistory(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value, networks: luaArray(value.networks ?? []) };
}

/** rail_route: routes, their pieces and segments as arrays. */
export function normalizeRailRoute(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value, routes: luaArray(value.routes ?? []).map((route: any) => ({ ...route,
    pieces: luaArray(route?.pieces ?? []), segments: luaArray(route?.segments ?? []) })) };
}

/** One train_status row: cars and schedule records as arrays, cargo, fuel and fluid as objects. */
function trainRow(train: any): any {
  if (!train || typeof train !== "object") return train;
  const schedule = train.schedule && typeof train.schedule === "object" ? { ...train.schedule,
    records: luaArray(train.schedule.records ?? []).map((record: any) => record?.wait === undefined ? record
      : { ...record, wait: luaArray(record.wait) }),
    ...(train.schedule.interrupt_list === undefined ? {} : { interrupt_list: luaArray(train.schedule.interrupt_list) }) } : undefined;
  return { ...train, cars: luaArray(train.cars ?? []).map((car: any) => ({ ...car,
    ...(car?.cargo === undefined ? {} : { cargo: luaObject(car.cargo) }),
    ...(car?.fuel === undefined ? {} : { fuel: luaObject(car.fuel) }),
    ...(car?.fluid === undefined ? {} : { fluid: luaObject(car.fluid) }) })),
    ...(schedule === undefined ? {} : { schedule }) };
}

/** train_status: trains as an array of rows. */
export function normalizeTrainStatus(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value, trains: luaArray(value.trains ?? []).map(trainRow),
    ...(value.not_found === undefined ? {} : { not_found: luaArray(value.not_found) }) };
}

/** train_history: rows and laps as arrays, cargo as objects. */
export function normalizeTrainHistory(value: any): any {
  if (!value || typeof value !== "object") return value;
  return { ...value, rows: luaArray(value.rows ?? []).map((row: any) => row?.cargo === undefined ? row
    : { ...row, cargo: luaObject(row.cargo) }), laps: luaArray(value.laps ?? []) };
}

/** A plan step's train row (set_train_schedule's outcome). */
export const normalizeTrainRow = trainRow;
