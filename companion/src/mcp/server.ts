import { GameOperations, serveGame } from "../gameApi.js";
import { localiseDescribe, localiseSearch, prototypeLocale } from "../prototypeLocale.js";
import { randomUUID } from "node:crypto";
import { z } from "zod";
import { Bridge, DEFAULT_TASK_TIMEOUT_MS, ModError, OutcomeUnknownError, WriterRetiredError } from "../bridge.js";
import { RconClient } from "../rcon.js";
import { assertConnectionCompatibility, assertRuntimeCompatibility } from "../compatibility.js";
import { companionVersion, diagnoseConfig, type ConfigDiagnostic, type RconSettings } from "../config.js";
import { createOrdersTracker, createPackageQueue, packageFailures, packagesOpen, packageVerifications, readPackageQueue, type LivePlans, type RunDir } from "../coordination/orders.js";
import { PLAN_BUDGET_RULE, VERIFY_RULE } from "../coordination/ledger.js";
import { currentRunDir } from "../server/server.js";
import { createToolOutcomeLog, runRoot } from "../runs/telemetry.js";
import { eventSummary, NEXT_EVENT_MAX_SECONDS, nextEventSchema, RESEARCH_IDLE, researchIdleProblem, waitForEvent, type FailureDelivery, type IdleCue } from "./events.js";
import { normalizeObservation } from "./observation.js";
import { areaFields, areaIssue, blueprintName, blueprintPlaceFields, blueprintPlaceIssue, captureFields, configureFields, copySettingsFields,
  createPlatformFields, deconstructFields, deconstructIssue, entitySettings, executeRunPlan, exploreFields, getItemsFields, INSPECT_LIMIT, insertFields, insertIssue, inventoryRole,
  launchRocketFields, layoutFields, layoutIssue, moveEntityFields, planStatusSchema, platformRouteFields, platformSelector, planContract, queuePlanSchema, requestsFields, requestsIssue,
  routeIssue, runPlanSchema, settingsIssue, surfaceRef, tilesFields, tilesIssue, travelFields, upgradeFields, waitForPlanStatus, wirePolesFields,
  railRouteFields, trainScheduleFields, trainScheduleIssue, coupleFields, type RunPlanResult } from "./runPlan.js";
import { normalizeActivityLog, normalizeBeltJoins, normalizeCanPlace, normalizeConfigured, normalizeFactoryStatus, normalizeFifo, normalizeInspection, normalizeMapSummary, normalizePhysicalRoute, normalizePlacementSearch, normalizePlanDiagnostics, normalizePlatformStatus, normalizeProductionRequirements, normalizeRequests, normalizeRoute, normalizeWatches, normalizeBeltGraph, normalizePowerGraph, normalizePowerRemoval, normalizeMapRender, normalizePowerHistory, normalizeRailRoute, normalizeTrainStatus, normalizeTrainHistory, luaArray, planStatusSummary, queuedPlanSummary, toolPayloads } from "./toolPayloads.js";

export { normalizeObservation, toolPayloads };
export const MCP_SERVER_VERSION = companionVersion();

const position = z.object({ x: z.number(), y: z.number() }).strict();
const beltToGroundType = z.enum(["input", "output"]).optional();
const items = z.record(z.string(), z.number().int().positive());
/** activity_log's change journal filter (the mod's journal.changes). */
export const changesSchema = z.object({ since_tick: z.number().int().nonnegative().optional(),
  area: z.object({ left_top: position, right_bottom: position }).strict().optional(),
  surface: z.string().min(1).max(80).optional(), limit: z.number().int().min(1).max(64).default(16) }).strict();
const walkInput = position.extend({ arrival_mode: z.enum(["exact", "vicinity"]).default("exact"),
  arrival_radius: z.number().min(0.5).max(6).default(1) }).strict()
  .refine((p) => p.arrival_mode === "vicinity" || p.arrival_radius === 1,
    { message: "exact arrival uses the fixed 1-tile tolerance; use vicinity for a wider radius", path: ["arrival_radius"] });
// The wait that follows a queued or running plan, anchored one tick before the
// mod's tick: a plan that ends before the wait starts (even in that tick)
// returns plan_ended instead of queue_empty.
function nextEventAfter(tick: unknown) {
  const since = typeof tick === "number" && Number.isInteger(tick) ? { since_tick: Math.max(0, tick - 1) } : {};
  return { tool: "next_event", arguments: { timeout_seconds: NEXT_EVENT_MAX_SECONDS, ...since } };
}
/** A tool result; role words the idle FIFO hint for the session's role. */
export function result(value: unknown, isError = false, role?: SessionRole) {
  const raw = value && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown>
    : { status: isError ? "failed" : "completed", terminal: true, summary: String(value), next_action: null };
  const fifo = normalizeFifo(raw.fifo, role);
  const structured = fifo ? { ...raw, fifo } : raw;
  const observationSummary = typeof structured.tick === "number" && Array.isArray(structured.entities)
    ? `observation tick ${structured.tick}; entities ${structured.entities.length}` +
      `${typeof structured.omitted_entities === "number" ? ` (+${structured.omitted_entities} omitted)` : ""}; ` +
      `resources ${Array.isArray(structured.resource_patches) ? structured.resource_patches.length : 0}` +
      `${typeof structured.omitted_resource_patches === "number" ? ` (+${structured.omitted_resource_patches} omitted)` : ""}; ` +
      `ground items ${Array.isArray(structured.ground_items) ? structured.ground_items.length : 0}` +
      `${typeof structured.omitted_ground_items === "number" ? ` (+${structured.omitted_ground_items} omitted)` : ""}`
    : undefined;
  const summary = typeof structured.summary === "string" ? structured.summary
    : typeof structured.detail === "string" ? structured.detail
    : typeof structured.error === "string" ? structured.error
    : typeof observationSummary === "string" ? observationSummary
    : typeof structured.status === "string" ? structured.status
    : "structured result";
  const text = fifo?.hint ? `${fifo.hint}; ${summary}` : summary;
  return { content: [{ type: "text" as const, text: text.slice(0, 500) }], structuredContent: structured, isError };
}

// A write whose answer a transport fault lost has no known outcome
// (OUTCOME_UNKNOWN); a write from a replaced pilot's process is refused
// (WRITER_RETIRED). A message that starts with the mod's "CODE:" keeps that
// code (errors.lua's code()); anything else is TOOL_ERROR.
function failure(error: unknown, prefix = "Error") {
  const message = error instanceof Error ? error.message : String(error);
  if (error instanceof OutcomeUnknownError) {
    return result({ status: "outcome_unknown", terminal: true, code: "OUTCOME_UNKNOWN", summary: message,
      ...(error.accepted ? { ...error.accepted, physical_state: "unknown", last_known: error.lastKnown } : {}),
      ...(error.cancellation ? { cancellation: error.cancellation } : {}),
      next_action: null }, true);
  }
  const code = error instanceof WriterRetiredError ? "WRITER_RETIRED" : /^([A-Z][A-Z0-9_]*[A-Z0-9]):/.exec(message)?.[1] ?? "TOOL_ERROR";
  return result({ status: "failed", terminal: true, code, summary: `${prefix}: ${message}`, next_action: null }, true);
}

const toolResult = result;

/** Optional map_summary sections; each adds a top-level key of the same name
 *  (flows_all adds force_flows_all), scoped to charted chunks. */
export const MAP_SUMMARY_SECTIONS = ["stockpiles", "sites", "patches", "power", "problems", "flows_all"] as const;
/** logistics is read only when named; platforms is absent until a platform
 *  exists, elsewhere while the factory stands on one surface, alerts while
 *  the game shows none. */
/** map_render's layers: own entities, terrain (liquid, cliffs, trees, rocks) and resources. */
export const MAP_LAYERS = ["entities", "terrain", "resources"] as const;
export const FACTORY_STATUS_SECTIONS = ["lines", "problems", "power", "stock", "research", "body", "patches", "logistics", "platforms", "elsewhere", "alerts"] as const;

export type McpSurface = "full" | "read-only";
/** Who runs this MCP process, named in the origin of every cancel it makes:
 *  the session launcher passes --role (or FACTORIO_CODEX_ROLE). */
export const SESSION_ROLES = ["pilot", "strategist", "advisor", "supervisor", "unknown"] as const;
export type SessionRole = typeof SESSION_ROLES[number];
export const READ_ONLY_TOOLS = [
  "connect_status", "map_summary", "progression_status", "production_requirements",
  "describe_prototype", "search_prototypes", "observe_local", "inspect_entity", "plan_status", "can_place", "find_placement",
  "measure_belt", "belt_measurement", "factory_status", "activity_log", "next_event", "build_layout", "connect_entities",
  "blueprint_list", "blueprint_describe", "blueprint_export", "blueprint_place", "place_tiles", "platform_status",
  "set_watch", "clear_watch", "belt_graph", "power_graph", "power_removal", "map_render", "power_history",
  "rail_route", "train_status", "train_history",
] as const;

export async function connectStatus(
  bridge: () => Promise<Bridge>,
  configDiagnostic: () => ConfigDiagnostic,
  bindCompanion = true,
  role?: SessionRole,
) {
  const result = (value: unknown, isError = false) => toolResult(value, isError, role);
  const diagnostic = configDiagnostic();
  if (!diagnostic.ok) return result({ status: "offline", terminal: true, summary: `Offline: ${diagnostic.error}`, next_action: null }, false);
  const b = await bridge();
  let ping: any = await b.call("ping");
  assertRuntimeCompatibility(ping, companionVersion());
  if (!ping.companion_exists) {
    if (!bindCompanion) {
      return result({
        status: "connected", app_version: companionVersion(), protocol_version: ping.protocol_version,
        mod_version: ping.mod_version, factorio_version: ping.factorio_version, tick: ping.tick,
        companion_exists: false, companion_ever_created: ping.companion_ever_created,
        companion_dead: ping.companion_dead, read_only: true, ...bodyOf(ping), ...(ping.fifo ? { fifo: ping.fifo } : {}), ...policyErrors(ping), ...handlerErrors(ping),
        summary: "Connected read-only; no living Codex character is currently available",
      });
    }
    await b.call("spawn_companion", {});
    ping = await b.call("ping");
    assertRuntimeCompatibility(ping, companionVersion());
    if (!ping.companion_exists) throw new Error("native player 'Codex' did not provide a living character");
  }
  const away = bodyAway(ping);
  return result({
    status: "connected", app_version: companionVersion(), protocol_version: ping.protocol_version,
    mod_version: ping.mod_version, factorio_version: ping.factorio_version, tick: ping.tick,
    companion_exists: ping.companion_exists, companion_ever_created: ping.companion_ever_created,
    companion_dead: ping.companion_dead, ...bodyOf(ping), ...(ping.fifo ? { fifo: ping.fifo } : {}), ...policyErrors(ping), ...handlerErrors(ping),
    ...(away ? { summary: `Connected; the body is ${away}` } : {}),
  });
}

/** Where the body is, as ping reports it: {state, surface_ref, platform_name?, bound_for?, rebind_refused?}. */
function bodyOf(ping: any): { body?: { state: string; surface_ref?: string; platform_name?: string; bound_for?: string } } {
  return ping?.body && typeof ping.body === "object" ? { body: ping.body } : {};
}
/** A body on a trip is connected but away from any planet: aboard a platform
 *  or in a cargo pod. */
function bodyAway(ping: any): string | null {
  const body = bodyOf(ping).body;
  if (body?.state === "aboard_platform") return `aboard platform ${body.platform_name ?? body.surface_ref}: physical actions and hand-crafting fail with BODY_ABOARD until it lands; remote platform tools work`;
  if (body?.state === "in_transit") return `in a cargo pod (now over ${body.surface_ref})${body.bound_for ? `, bound for ${body.bound_for}` : ""}`;
  return null;
}

/** World-policy writes that failed on some surface (peaceful mode, enemy
 *  bases), as ping reports them; absent when there are none. */
function policyErrors(ping: any): { world_policy_errors?: unknown[] } {
  const errors = luaArray(ping?.world_policy_errors ?? []);
  return errors.length > 0 ? { world_policy_errors: errors } : {};
}

/** Errors a mod handler raised and its dispatcher caught, as ping reports
 *  them: the count since the save gained the ring and the newest few
 *  {tick, where, error}; absent when there are none. */
function handlerErrors(ping: any): { handler_errors?: { count: number; recent: unknown[] } } {
  const errors = ping?.handler_errors;
  if (!errors || typeof errors.count !== "number" || errors.count <= 0) return {};
  return { handler_errors: { count: errors.count, recent: luaArray(errors.recent ?? []) } };
}

type ToolRegistrar = {
  registerTool(name: string, config: unknown, handler: (args: any, extra?: { signal?: AbortSignal }) => Promise<unknown>): unknown;
};

function factoryStatusSummary(value: any): string {
  const lines: any[] = Array.isArray(value?.lines) ? value.lines : [];
  const states: Record<string, number> = {};
  for (const line of lines) states[line?.state ?? "unknown"] = (states[line?.state ?? "unknown"] ?? 0) + 1;
  const parts = [`${lines.length} lines${lines.length ? ` (${Object.entries(states).map(([state, count]) => `${count} ${state}`).join(", ")})` : ""}`];
  if (Array.isArray(value?.problems)) {
    const destroyed = value.problems.filter((row: any) => row?.status === "destroyed").length;
    parts.push(`${value.problems.length} problems${destroyed ? ` (${destroyed} destroyed)` : ""}`);
  }
  if (Array.isArray(value?.alerts) && value.alerts.length > 0) parts.push(`alerts: ${value.alerts.map((row: any) => `${row.count} ${row.type}`).join(", ")}`);
  // Labs stand still: a research_idle problem, or labs with no current research.
  const research = value?.research;
  if (researchIdleProblem(value?.problems) || (research && research.labs?.count > 0 && !research.current)) parts.push(RESEARCH_IDLE);
  if (value?.body) parts.push(`queue ${value.body.queue_depth ?? 0}${value.body.human_control ? ", human hold" : ""}`);
  if (value?.trial) parts.push(`trial ${value.trial.status}, ${value.trial.remaining_seconds} s left`);
  if (Array.isArray(value?.elsewhere) && value.elsewhere.length > 0) parts.push(`${value.elsewhere.length} other surface${value.elsewhere.length === 1 ? "" : "s"} in elsewhere`);
  return `tick ${value?.tick}${typeof value?.surface === "string" ? ` on ${value.surface}` : ""}: ${parts.join("; ")}`;
}

function platformStatusSummary(value: any): string {
  if (value?.platform) {
    const p = value.platform;
    const where = p.location ? ` at ${p.location}` : p.travel ? ` from ${p.travel.from} to ${p.travel.to}` : "";
    if (!value.hub) return `tick ${value.tick}: platform ${p.name} ${p.state}${where}; no hub yet`;
    const missing: any[] = Array.isArray(value.ghosts?.missing) ? value.ghosts.missing : [];
    return `tick ${value.tick}: platform ${p.name} ${p.state}${where}; ${value.foundation?.tiles ?? 0} foundation tiles, `
      + `${(value.entities?.length ?? 0) + (value.omitted_entities ?? 0)} entities, ghosts miss ${missing.length} item kinds`;
  }
  const rows: any[] = Array.isArray(value?.platforms) ? value.platforms : [];
  const count = rows.length + (value?.omitted_platforms ?? 0);
  return `tick ${value?.tick}: ${count} platform${count === 1 ? "" : "s"}${rows.length
    ? `: ${rows.map((row) => `${row.name} ${row.state}${row.location ? ` at ${row.location}` : row.travel ? ` from ${row.travel.from} to ${row.travel.to}` : ""}`).join("; ")}` : ""}`;
}

/** Register the complete public surface against an injectable bridge provider.
 *  Tests use the same handlers with a fake Bridge to prove the exact Lua DTOs.
 *  runDir names the current run, whose ledger supplies the attached orders;
 *  each call's outcome goes to that run's tool_outcomes.jsonl under runsRoot. */
export function registerGameOperations(
  server: ToolRegistrar,
  bridge: () => Promise<Bridge>,
  configDiagnostic: () => ConfigDiagnostic,
  surface: McpSurface = "full",
  runDir: RunDir = () => null,
  role: SessionRole = "unknown",
  runsRoot: () => string = () => runRoot(),
): void {
  if ((role === "strategist" || role === "advisor") && surface !== "read-only")
    throw new Error(`${role} requires the read-only MCP surface`);
  // Every result here words the idle hint for this session's role.
  const result = (value: unknown, isError = false) => toolResult(value, isError, role);
  const orders = createOrdersTracker(runDir);
  const failureDelivery: FailureDelivery = { keys: null };
  // The idle interval whose cue this session's next_event already gave.
  const idleCue: IdleCue = {};
  // The mod's FIFO for a new orders block: each queued package's plan as it is now.
  const livePlans = async (): Promise<LivePlans | undefined> => {
    try { return await (await bridge()).call<LivePlans>("event_state"); } catch { return undefined; }
  };
  const outcomes = createToolOutcomeLog(runDir, role, runsRoot);
  // Every result carries the strategist's orders once per new ledger revision;
  // its outcome is logged without waiting for the write.
  const tools: ToolRegistrar = { registerTool: (name, config, handler) =>
    server.registerTool(name, config, async (args, extra) => {
      const started = performance.now();
      let value: unknown;
      try { value = await handler(args, extra); }
      catch (error) {
        void outcomes.record(name, performance.now() - started, { isError: true, structuredContent: { status: "thrown",
          ...(typeof (error as { code?: unknown })?.code === "string" ? { code: (error as { code: string }).code } : {}),
          summary: error instanceof Error ? error.message : String(error) } });
        throw error;
      }
      void outcomes.record(name, performance.now() - started, value);
      return orders.attach(value, orders.changed() ? await livePlans() : undefined);
    }) };
  // signal (the MCP request's) stops the poll of a read the game runs as a job.
  const rpc = async (method: any, params: unknown = {}, signal?: AbortSignal, normalize = (value: any) => value) => {
    try { return result(normalize(await (await bridge()).call(method, params, signal))); }
    catch (error) { return failure(error); }
  };
  // A remote action on a space platform (its window, no body): one RPC that
  // acts at once and answers with the step's outcome.
  const remote = async (method: any, params: unknown, summary: (value: any) => string, normalize = (value: any) => value) => {
    try {
      const value: any = normalize(await (await bridge()).call(method, params));
      return result({ ...value, status: "completed", terminal: true, summary: summary(value), next_action: null });
    } catch (error) { return failure(error); }
  };
  // A TUI turn interruption aborts the MCP request; the bridge then
  // requests cancellation of the owned task, naming the tool and role in the
  // cancel's origin.
  const task = async (tool: string, type: string, params: Record<string, unknown>, signal?: AbortSignal) => {
    try {
      const terminal = await (await bridge()).enqueueAndWaitResult({ type, ...params } as never, { tool, role, ...(signal ? { signal } : {}) });
      const status = terminal.status === "done" ? "completed" : terminal.status;
      return result({ status, terminal: true, summary: terminal.detail || status,
        ...(terminal.task_id !== undefined ? { task_id: terminal.task_id } : {}),
        ...(terminal.cancellation ? { cancellation: terminal.cancellation } : {}),
        ...(terminal.human_control ? { human_control: true } : {}),
        ...(terminal.outcome ?? {}), next_action: null }, status === "failed" || status === "cancelled");
    } catch (error) { return failure(error); }
  };
  const runPlan = async (input: unknown, signal?: AbortSignal, tool = "run_plan") => {
    const parsed = runPlanSchema.parse(input);
    try {
      const outcome = await executeRunPlan(await bridge(), parsed, signal, undefined, tool, role);
      const terminal = ["completed", "partial", "failed", "cancelled"].includes(outcome.status);
      return result(normalizePlanDiagnostics({ ...outcome, terminal, next_action: terminal ? null
        : nextEventAfter(outcome.source_tick) }),
      outcome.status === "failed" || outcome.status === "cancelled");
    } catch (error) {
      if (error instanceof OutcomeUnknownError || error instanceof WriterRetiredError) return failure(error);
      const message = error instanceof Error ? error.message : String(error);
      const status = signal?.aborted ? "cancelled" : "failed";
      const outcome: RunPlanResult = {
        status,
        outcomes: [],
        observation_error: message,
        execution: { mode: "sequential_nontransactional", rollback: "none", effects_state: "unknown" },
      };
      return result(normalizePlanDiagnostics({ ...outcome, terminal: true, next_action: null }), true);
    }
  };
  // A plan action as one tool: a one-step plan, or its dry run as a read-only mod check.
  const step = (action: string) => async ({ check_only, ...params }: Record<string, unknown>, signal?: AbortSignal) => {
    if (check_only) return rpc(action, { ...params, check_only: true }, signal, normalizeBeltJoins);
    return runPlan({ steps: [{ action, ...params }] }, signal, action);
  };
  const checkOnly = surface === "full" ? z.boolean().default(false) : z.literal(true).default(true);
  const issue = <T>(check: (value: T) => string | null) => (value: T, context: z.RefinementCtx) => {
    const message = check(value);
    if (message) context.addIssue({ code: "custom", message });
  };
  // A dry run may check another planet's ground while the body is away; a
  // build's surface is the plan's (queue_plan surface).
  const drySurface = (value: { surface?: unknown; check_only?: boolean }) =>
    value.surface !== undefined && value.check_only !== true ? "surface is for the dry run (check_only: true); queue_plan surface sets a build's" : null;
  const layoutSchema = z.object({ ...layoutFields, check_only: checkOnly, surface: surfaceRef.optional() }).strict()
    .superRefine(issue(layoutIssue)).superRefine(issue(drySurface));
  const placeBlueprintSchema = z.object({ ...blueprintPlaceFields, check_only: checkOnly }).strict().superRefine(issue(blueprintPlaceIssue));
  const tilesSchema = z.object({ ...tilesFields, check_only: checkOnly }).strict().superRefine(issue(tilesIssue));
  const routeSchema = z.object({ kind: z.enum(["belt", "pipe", "power"]), prototype: z.string().min(1), from: position, to: position,
    via: z.array(position).min(1).max(8).optional(),
    max_length: z.number().int().min(1).max(200).default(200), fluid: z.string().min(1).optional(),
    underground: z.union([z.string().min(1), z.literal(false)]).optional(), check_only: checkOnly }).strict()
    .refine((p) => p.via === undefined || p.kind !== "power", { message: "via routes belts and pipes", path: ["via"] });
  const areaSchema = (fields: Record<string, z.ZodType>) => z.object({ ...areaFields, ...fields }).strict().superRefine(issue(areaIssue));
  const named = z.object({ name: blueprintName }).strict();
  const dryRun = surface === "full" ? " check_only: true is a dry run that builds nothing." : " Dry run only: checks without building.";
  // What a layout dry run reports as data, never as a failure.
  const oreReport = "on_ore (each placement but a drill whose footprint covers resource tiles, with the tiles by resource),"
    + " mixed_ore (each drill whose mining area holds more than one resource it can mine: mines, the one with the most"
    + " tiles, and also, the rest by tile count), drill_ore (each drill's charted resource amount in its mining area by resource, or"
    + " yield_percent for an infinite one)";
  const fluidReport = "open_fluid_ports (a planned pump, boiler, engine, tank or other fluid machine with a fluid box no"
    + " planned or existing connection meets, a pipe run's end, a pipe-to-ground's open side; port is the tile it points at)";
  // Recipe-aware crafter ports: facts about each port, never a fix.
  const portFluidReport = " port_fluids: each port of a planned crafting machine whose recipe takes or makes a fluid, with"
    + " role (input or output), fluid (the one its recipe puts there; absent when not known), meets (the planned or"
    + " existing fluid entity connected there, else nothing), carries (the fluids that system holds or its planned"
    + " sources put in: crafter outputs, boiler steam, an offshore pump's liquid, a pumpjack's resource), and mismatch:"
    + " true when carries holds another fluid. closed: true marks a port of a box the recipe leaves unused (the game"
    + " connects nothing there) that something meets. Data, not a failure.";
  // Belt joins: facts measured on Factorio 2.0.77, never advice.
  const joinReport = "belt_joins (each planned belt, underground exit or splitter output that lands on a standing belt or on a"
    + " planned belt another belt also feeds, each planned inserter or drill drop onto a belt, each standing belt feeding a planned"
    + " belt, and each standing side input a planned belt turns from a curve into a side-load: name, x, y and standing of the"
    + " receiving belt; from {name, x, y, standing}; join straight (lanes kept: from behind, or the one side input of a transport"
    + " belt with nothing behind it, which turns), side_load (both source lanes onto the near lane; onto an underground belt only"
    + " the source lane over an entrance's back half or an exit's front half) or drop (the lane on the drop point's side of the"
    + " belt's centre line; on the line, the right lane); lanes [{lane: left or right facing the receiving belt's direction,"
    + " items: on that lane of that belt tile now, or what the layout's other inputs put there, adds: what this source puts there"
    + " (a drill the items of the resources it mines, a standing belt its lanes now, a planned run its own sources; null when"
    + " unknown: a run nothing feeds), mixes: true when the lane would carry more than one item kind, null"
    + " when an unknown leaves it open; a splitter's outputs each count all it takes in}])."
    // Inserter sources and standing twins: facts only, in their own sentences.
    + " An inserter's adds is what its pickup gives: a crafter's recipe products, a chest's items now, a belt's lanes now or"
    + " planned carry; with whitelist filters only those (the filters alone when the pickup is unknown), with blacklist ones"
    + " less them; null for an empty chest, a crafter with no recipe or another pickup. A planned belt piece the same as one"
    + " standing there (name, position, direction) stands now (standing true, items and adds include its lanes now); its join with another standing belt"
    + " is a row only when the build changes the join's kind";
  // The dry run's bill: arithmetic over carried items, stock totals and own line rates, nothing reserved.
  const billReport = " materials is the bill: per item it places or starts an entity with, count, carried, in_stock (own chests and"
    + " machine outputs on that surface, as last read), short (what carried items, queued hand-crafts and in_stock leave; one pool"
    + " serves every row), made_per_min and minutes_at_rate (own lines; the short at that rate); a short splits into"
    + " hand_craftable with hand_craft_s (at the body's crafting speed, stock first, within four recipe levels), gatherable and"
    + " needs_machine (no hand recipe makes it now); walk_s_lower_bound: straight-line walk from the body to the nearest own"
    + " holder of an item it must fetch.";
  // build_layout names every top-level field of its dry run's answer; the
  // sections it shares with blueprint_place are described there once.
  const dryAnswer = " Its answer: ok; anchor (given or found); rotation (0: as given); failed [{index (0-based into entities)"
    + " or connection, code, reason}]; placed [{name, x, y, direction}] in build order, absent when a placement or route"
    + " fails; replaces [{index, name, x, y, direction, existing, change}]: a placement over an own entity it turns (rotate)"
    + " or, as a ghost, replaces (replace: another of its fast-replace group); by hand any other entity there fails"
    + " BLOCKED; clears: the count of footprints with trees or rocks it mines; direction_warnings (index, requested,"
    + " will_face); unobtainable: the ITEM_UNOBTAINABLE rows, once all fits; rails: the rail routes; mode ghosts adds"
    + " already, needs_planned_tiles, tiles and missing.";
  const dryReport = " Reports: inserters (picks_from, drops_into: a planned or existing entity, or"
    + " nothing; max_items_per_second, the prototype's upper bound), belt_ends (belts nothing ahead takes from: a run's end, one"
    + " facing a reversed belt or an underground exit's back, an entrance with no exit), unpowered (machines no pole covers),"
    + " isolated_poles (no wire reaches), on_ore, mixed_ore, drill_ore, open_fluid_ports, belt_joins and port_fluids (each as"
    + " blueprint_place's dry run describes it), materials and ground_items. A planned fluid entity that would join two fluids"
    + " already standing through the layout's own pipes fails BLOCKED (would join X and Y pipes)." + billReport
    + " When something fails, the bill covers the whole layout: failed placements and the routes found."
    + " ground_items: footprint stacks picked up first ({index, note}).";
  // Shared facts of building by hand and of auto_supply.
  const groundNote = " Item stacks lying on a footprint are taken into the inventory first (picked_up: item, count, x, y);"
    + " GROUND_ITEMS_NO_ROOM when one does not fit.";
  const enclosedNote = " An auto_supply fetch the body cannot walk to from inside its own buildings fails BODY_ENCLOSED;"
    + " step_out names the building it stepped out through, or why it could not.";
  // connect_entities plans the route as a read; the build is a direct
  // build_plan task, and a power route is then checked for continuity.
  const connectRoute = async ({ check_only, ...p }: z.infer<typeof routeSchema>, signal?: AbortSignal) => {
    // The whole tool, route search and inspections included, returns under
    // the MCP tool timeout: the build's guard counts from here.
    const started = Date.now();
    const b = await bridge();
    // Belt joins are a belt dry run's data: a build skips their reads.
    const route: any = normalizePhysicalRoute(await b.call("connect_entities", toolPayloads.connectEntities({ ...p, joins: check_only === true && p.kind === "belt", check_only: check_only === true }), signal));
    // No route fits: the search's typed failure, and nothing is built.
    if (route.failure) {
      const { failure: { reason, ...failure }, ...rest } = route;
      return result({ ...rest, ...failure, ...(check_only ? { check_only: true } : {}), status: "failed", terminal: true,
        summary: reason, next_action: null }, true);
    }
    if (check_only) return result({ ...route, check_only: true, status: "completed", terminal: true,
      summary: `route of ${route.steps.length} pieces planned; nothing built`, next_action: null });
    const terminal = route.steps.length === 0 ? undefined
      : await b.enqueueAndWaitResult({ type: "build_plan", ...toolPayloads.buildPlan(route.steps, { auto_craft: true, stop_on_error: true }) } as never,
        { tool: "connect_entities", role, deadlineMs: started + DEFAULT_TASK_TIMEOUT_MS,
          returnByMs: started + DEFAULT_TASK_TIMEOUT_MS, ...(signal ? { signal } : {}) });
    const evidence = terminal?.cancellation ? { task_id: terminal.task_id, cancellation: terminal.cancellation } : {};
    const detail = terminal?.detail || (terminal ? terminal.status : "endpoints already have a physical connection");
    if (terminal && (terminal.cancellation || terminal.status !== "done")) return result({ ...route, ...evidence,
      ...(terminal.outcome ?? {}), ...(terminal.human_control ? { human_control: true } : {}),
      status: terminal.status === "done" ? "completed" : terminal.status, terminal: true,
      summary: detail + (p.kind === "power" && terminal.status === "done"
        ? "; electrical continuity was not checked after cancellation was requested" : ""), detail, next_action: null },
    terminal.status === "failed" || terminal.status === "cancelled");
    if (p.kind !== "power") return result({ ...route, status: "completed", terminal: true, summary: detail, detail, next_action: null });

    const ordered = [p.from, ...route.steps.map((step: any) => ({ x: step.x, y: step.y })), p.to];
    const inspected: Array<{ position: { x: number; y: number }; network_id: number | null }> = new Array(ordered.length);
    for (let offset = 0; offset < ordered.length; offset += INSPECT_LIMIT) {
      const points = ordered.slice(offset, offset + INSPECT_LIMIT);
      const response: any = normalizeInspection(await b.call("inspect", toolPayloads.inspect(points)));
      for (let local = 0; local < points.length; local++) {
        const point = points[local]!;
        const entity = response.entities?.[local];
        inspected[offset + local] = { position: point,
          network_id: typeof entity?.electrical?.network_id === "number" ? entity.electrical.network_id : null };
      }
    }
    const missing = inspected.flatMap((entry, index) => entry.network_id === null ? [index] : []);
    if (missing.length > 0) {
      return result({ ...route, placement: { requested: route.steps.length, placed: route.steps.length, complete: true },
        status: "placed_unverified", terminal: true,
        summary: `placed ${route.steps.length}/${route.steps.length}; electrical network evidence missing for ${missing.length} route member(s)`,
        validation: { missing_member_indexes: missing }, next_action: null });
    }
    const firstNetwork = inspected[1]?.network_id ?? inspected[0]?.network_id ?? null;
    const lastNetwork = inspected[inspected.length - 2]?.network_id ?? inspected[inspected.length - 1]?.network_id ?? null;
    const fromCovered = firstNetwork !== null && inspected[0]?.network_id === firstNetwork;
    const toCovered = lastNetwork !== null && inspected[inspected.length - 1]?.network_id === lastNetwork;
    let splitAfter: number | null = null;
    for (let index = 0; index < inspected.length - 1; index++) {
      if (inspected[index]?.network_id === null || inspected[index]?.network_id !== inspected[index + 1]?.network_id) {
        splitAfter = index; break;
      }
    }
    const connected = fromCovered && toCovered && splitAfter === null;
    return result({ ...route,
      placement: { requested: route.steps.length, placed: route.steps.length, complete: true },
      endpoint_coverage: {
        from: { covered: fromCovered, network_id: inspected[0]?.network_id ?? null },
        to: { covered: toCovered, network_id: inspected[inspected.length - 1]?.network_id ?? null },
      },
      network_continuity: { connected, split_after_index: splitAfter,
        split: splitAfter === null ? null : { from: inspected[splitAfter], to: inspected[splitAfter + 1] } },
      status: connected ? "connected" : "placed_unconnected", terminal: true,
      summary: connected ? `placed ${route.steps.length}/${route.steps.length}; electrical route connected`
        : `placed ${route.steps.length}/${route.steps.length}; electrical route is not continuous`,
      detail, next_action: null,
    });
  };
  tools.registerTool("connect_status", { description: "Check config, RCON, mod and protocol versions, then bind the connected native player named Codex.", inputSchema: z.object({}).strict() }, async () => {
    try {
      return await connectStatus(bridge, configDiagnostic, surface === "full", role);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      return result({ status: "offline", terminal: true, summary: `Offline: ${message}`, next_action: null }, false);
    }
  });
  tools.registerTool("observe_local", { description: "Nearby entities, ground items and resource patches around the body; character.crafting.queue_s is the hand-crafting seconds still queued; character.free_slots its empty main-inventory slots, character.inventory what it carries (radius 1 reads little else). compact is bounded; full returns more, out to 20 tiles (requested_radius says when you asked for more), and takes a few game ticks.", inputSchema: z.object({ radius: z.number().int().min(1).max(30).default(15), detail: z.enum(["compact", "full"]).default("compact") }).strict() }, async ({ radius, detail }, extra) => {
    try { return result(normalizeObservation(await (await bridge()).call("observe_local", { radius, detail }, extra?.signal))); }
    catch (error) { return failure(error); }
  });
  tools.registerTool("measure_belt", {description: "Start a background sample of arrivals on each transport segment lane. Returns measurement_id and due_tick. Initially present items are excluded.", inputSchema: position.extend({surface:surfaceRef.optional(), duration_ticks:z.number().int().min(2).max(7200)})}, p => rpc("measure_belt",p));
  tools.registerTool("belt_measurement", {description: "Read a measurement by ID: status, ticks, and per-item left/right counts. Items/min = count * 3600 / elapsed ticks.", inputSchema:z.object({measurement_id:z.number().int().positive()})}, p => rpc("belt_measurement",p));
  // Belts, inserter hands and belt traces (belt_trace.lua): readings only.
  // Inserter throughput: prototype arithmetic, an upper bound.
  const inserterRate = " An inserter gives max_items_per_second: an upper bound from its rotation and extension speed, pickup and"
    + " drop distance and hand size with the force's research stack bonus now (a placed one's quality and stack size override too);"
    + " a belt pickup, low power, an empty source or a full target only lower it.";
  const inspectBelts = ` A belt gives lanes (item counts on its left and right lane, along its direction) and lane_mix: empty, pure (one item kind), separated (one kind per lane, not the same) or mixed (a lane holds more than one kind); a splitter's left and right sum both its belts, and its lane_mix judges each of their lanes alone. An inserter gives holding: the item, count and quality in its hand (null when empty).${inserterRate} trace "up" (what feeds each belt read) or "down" (where its items go) follows the belt through side-loads, undergrounds and splitters, at most 400 belts per call, over own belts in charted chunks only. Per lane it gives items (counts on the traced belts), first_seen (the nearest traced belt carrying each item, with belts_from_start) and sources: inserters and mining drills dropping onto it (lane, holding, pickup_target, a drill's adds), side_load belts (onto an underground, only the feeder_lane its hood lets through), splitters, loaders and, down, belts joining it, with the items on them. truncated: the 400-belt cap ended it; loop: it came back to the start belt; stopped counts belts not entered (uncharted, other_force).`;
  // area: one listing of own entities in a charted area (inspect.lua area_rows), compact rows only.
  const inspectArea = " Or give area {left_top, right_bottom} instead of positions: at most 64 x 64 tiles with every chunk under it"
    + " charted (any area on a platform); it lists the own entities whose box reaches into it (never a character), read through"
    + " the chart like remote positions, as rows of name, position, direction and, where present, a ghost's ghost_name, a crafter's"
    + " recipe, a pipe's or tank's fluid, an underground belt's belt_to_ground_type (input or output) or a splitter's input_priority, output_priority and filter where set: at most 200 rows, omitted counts the rest. Positions give the full detail; trace goes with positions.";
  tools.registerTool("inspect_entity", { description: `Inspect up to ${INSPECT_LIMIT} exact positions (the entity whose footprint holds each; an empty position is an error naming the nearest entity): contents by inventory, settings, status; at a rocket silo's centre the silo with its rocket (parts, cargo, weight, auto requests), a landing pad's stock and requests. Beyond 30 tiles only own entities in charted chunks are read, marked remote: true. surface reads another planet or platform. Input: {"positions":[{"x":1.5,"y":2.5}]}.${inspectArea}${inspectBelts} A train stop adds station {name, trains_limit, priority, trains_count, stopped_train, serves (the heading of the trains it serves), rail}; a rail signal signal {state, chain_state, governs (the heading of the trains it governs), rails}; a rail rail {ends, segment_length, block_trains}; a wagon or locomotive car {facing, index, front, back} and its train (train_status's row).`, inputSchema: z.object({ positions: z.array(position).min(1).max(INSPECT_LIMIT).optional(),
    area: z.object({ left_top: position, right_bottom: position }).strict().optional(), surface: surfaceRef.optional(), trace: z.enum(["up", "down"]).optional() }).strict()
    .refine((p) => (p.positions === undefined) !== (p.area === undefined), { message: "give exactly one of positions or area" })
    .refine((p) => p.trace === undefined || p.positions !== undefined, { message: "trace goes with positions", path: ["trace"] }) }, async ({ positions, area, surface, trace }) => {
    try {
      if (area) {
        const listed: any = await (await bridge()).call("inspect", { area, ...(surface === undefined ? {} : { surface }) });
        return result(listed && typeof listed === "object" ? { ...listed, entities: luaArray(listed.entities) } : listed);
      }
      return result(normalizeInspection(await (await bridge()).call("inspect", toolPayloads.inspect(positions!, surface, trace))));
    }
    catch (error) { return failure(error); }
  });
  // Read-only graphs and maps of one place, from the mod's charted own
  // entities (belt_trace.lua graph, power_graph.lua, map_render.lua).
  const areaInput = z.object({ left_top: position, right_bottom: position }).strict();
  const beltGraphSchema = z.object({ position, direction: z.enum(["up", "down", "both"]).default("down"),
    max_belts: z.number().int().min(1).max(1000).default(400), surface: surfaceRef.optional() }).strict();
  tools.registerTool("belt_graph", { description: "The belt system around one own belt, splitter, underground or loader (position) as a graph, read through the chart: up (what feeds it), down (where it goes) or both (every belt joined to it, so feeds meeting in a splitter and the branches leaving it all show), at most max_belts belts (default 400, up to 1000). nodes: segment (straight belts of one direction in a row: from, to, length), turn, underground (entrance and exit: from, to, span; or unpaired), splitter (input_priority, output_priority, filter), loader, belt; each with lanes (items on its left and right lane along its direction) and mix (empty, pure, separated, mixed); unwalked nodes are belts next to the walk that the direction (reason direction) or the cap (limit) left out. edges run with the flow: plain (lanes keep their side) or side_load onto the receiver's lane (onto an underground only feeder_lane passes its hood); splitter_input and splitter_output name the splitter's side (left or right along its direction). sources: inserters and drills dropping onto a node (lane, holding, pickup_target, a drill's adds) and output loaders; consumers: inserters taking from a node (drop_target) and input loaders; ends: nodes nothing leaves; heads: nodes nothing enters; exits: where the walk would enter uncharted land or another force's belt (node, reason). truncated: the cap ended it. start_node is the node of the position.", inputSchema: beltGraphSchema }, async (p, extra) =>
    rpc("belt_graph", beltGraphSchema.parse(p), extra?.signal, normalizeBeltGraph));
  const powerGraphSchema = z.object({ area: areaInput.optional(), positions: z.array(position).min(1).max(64).optional(), surface: surfaceRef.optional() }).strict()
    .refine((p) => (p.area === undefined) !== (p.positions === undefined), { message: "give exactly one of area or positions" });
  tools.registerTool("power_graph", { description: "Own electric poles and their copper wires, in an area (at most 64 x 64, charted) or at up to 64 pole positions. poles (at most 256): i, name, position, network (electric network id), supply (supply distance), wires (every copper wire: the pole at its other end with name and position, and i when it is listed, else outside: true and its network), boundary (a wire leaves the listed poles), hidden_wires (wires into uncharted land or another force); a power switch has switch_on. boundary_poles counts the boundary poles. networks: one row per network listed, from the mod's registry (no walk): generators by power kind, has_generation, accumulators and consumers (counts), demand_w, poles_listed and, with an area, consumers_in_area. With an area, unpowered names its electric consumers on no network. A machine is on a network through a pole's supply area (a square of side 2 x supply around it overlapping its box), never by wire: wires only join poles.", inputSchema: powerGraphSchema }, async (p, extra) =>
    rpc("power_graph", powerGraphSchema.parse(p), extra?.signal, normalizePowerGraph));
  const powerRemovalSchema = z.object({ positions: z.array(position).min(1).max(64).optional(), area: areaInput.optional(),
    name: z.string().min(1).optional(), surface: surfaceRef.optional() }).strict()
    .refine((p) => (p.area === undefined) !== (p.positions === undefined), { message: "give exactly one of area or positions" })
    .refine((p) => p.name === undefined || p.area !== undefined, { message: "name goes with area", path: ["name"] });
  tools.registerTool("power_removal", { description: "A dry calculation, nothing changes: what removing own electric poles would cut off. Give pole positions, or an area (with name to take only poles of that name). It walks the copper wires out from the poles wired to the removed ones, without them: each piece keeps power once a generator stands in the supply area of one of its poles (powered), is cut_off when its walk ends without one, or unknown when the walk could not finish (max_walk poles, or wires into uncharted land or another force: hidden_wires). pieces: state, poles_reached, from (where it starts), accumulators (it runs only until they drain). cut_off_poles (and the count) are the poles that lose their generators. consumers_losing_power (count, losing_by_name): electric consumers that only removed poles cover (reason uncovered) or only cut-off poles cover (isolated); consumers_maybe_losing_power: only unknown pieces cover them. Consumers already without a generator are left out. networks_before: the removed poles' networks from the registry. A generator here is a producer entity in a supply area (steam engine, turbine, solar panel, ...), not whether it runs now.", inputSchema: powerRemovalSchema }, async (p, extra) =>
    rpc("power_removal", powerRemovalSchema.parse(p), extra?.signal, normalizePowerRemoval));
  const mapRenderSchema = z.object({ area: areaInput, layers: z.array(z.enum(MAP_LAYERS)).min(1).max(MAP_LAYERS.length).optional(),
    surface: surfaceRef.optional() }).strict();
  tools.registerTool("map_render", { description: "A text map of one charted area of at most 64 x 64 tiles, anywhere charted, two characters a tile. layers (default [\"entities\"]): entities (own entities), terrain (liquid tiles ~ (water, deep water, lava, ...), cliffs %, trees t, rocks r), resources (every resource tile, also under buildings: its letter (j iron-ore, d copper-ore, k coal, y stone, z uranium-ore, w crude-oil, others in the legend) and its amount level 1-4; the legend gives the bounds: 1 under 1000, 2 under 5000, 3 under 20000, 4 from 20000, or by yield for an infinite resource 1 under 50%, 2 under 100%, 3 under 200%, 4 from 200%). A cell shows an entity first, then a cliff, a resource, a rock, a tree, a liquid tile. resources: per resource name, glyph, tiles, amount (total), covered (tiles under an entity glyph), infinite, runs (exact amounts by row: {x, y, amounts: one per tile from x on}). terrain: liquid {tiles, names (tiles by tile name), covered, runs {x, y, length}}, cliffs {count, positions (at most 64)}, trees, rocks (counts). lines (an x axis naming the first column and every tenth, a row of last x digits, then one row per y labelled with y; a cell is the tile from x to x + 1), legend (each glyph used: what it means and the entity names behind it), machines (each numbered machine: glyph, name, position, recipe). Glyphs: belts > < ^ v by direction; underground i (entrance) or o (exit) with its direction; splitter S with its direction on both tiles; loader l; inserters b burner, n inserter, L long-handed, f fast, u bulk, s stack, with an arrow from pickup to drop; poles p small, P medium, B big, Q substation, e other; C chest, c logistic chest; = pipe; # wall; machines a letter by type over their whole footprint with their number mod 10 (F furnace, A assembling machine, D mining drill, R lab, K boiler, G generator, ...); g ghost; ? other; . empty.", inputSchema: mapRenderSchema }, async (p, extra) =>
    rpc("map_render", mapRenderSchema.parse(p), extra?.signal, normalizeMapRender));
  const powerHistorySchema = z.object({ window_ticks: z.number().int().min(60).max(1_296_000).optional(),
    since_tick: z.number().int().nonnegative().optional(),
    network_id: z.number().int().nonnegative().optional(), surface: surfaceRef.optional() }).strict()
    .refine((p) => p.window_ticks === undefined || p.since_tick === undefined, { message: "give window_ticks or since_tick, not both" });
  tools.registerTool("power_history", { description: "What each electric network did over the last window_ticks (60 a second; default 36000, ten minutes; at most 1296000, six hours) or since_tick (from that tick to now; not in the future), from samples the mod takes itself once a second of the 16 networks with the most nameplate and demand: no polling of yours. It keeps the last ten minutes of each network's one-second samples and six hours of minute rows rolled up from them. networks (worst first): network_id, samples (one-second samples counted), first_tick, last_tick, satisfaction {min, avg, last} (1 while no consumer is short of power, else production over demand), short_samples and short_ticks (samples under 1 and their time), production_w and demand_w {min, avg, max, last} (production: the statistics' five-second average; demand: the consumers trying to run, nominal), resolution (second: the one-second samples cover the window; mixed: minute rows before them; minute: rows alone, a network not sampled for ten minutes). A minute row counts whole, so first_tick may be up to a minute before the window. covered_from_tick: where the answer starts; beyond_history: true when the window reaches back further than the kept history. A network appears once sampled in the window; a merged or split network gets a new id with its own history, and the old id stays readable for six hours; network_id picks one. surface reads another planet or platform. To prove power through a job, read since_tick = the job's start.", inputSchema: powerHistorySchema }, async (p) =>
    rpc("power_history", powerHistorySchema.parse(p), undefined, normalizePowerHistory));
  const railRouteSchema = z.object({ ...railRouteFields }).partial().extend({
    routes: z.array(z.object(railRouteFields).strict()).min(1).max(8).optional() }).strict()
    .refine((p) => (p.routes === undefined) === (p.start !== undefined && p.direction !== undefined && p.segments !== undefined)
      && (p.routes === undefined || (p.start === undefined && p.direction === undefined && p.segments === undefined)),
      { message: "give start, direction and segments, or routes" });
  tools.registerTool("rail_route", { description: `Lay out track (rail, train, curve, turn): the rail pieces of Factorio 2.0 a route takes, from start heading direction (0 north, 4 east, 8 south, 12 west; odd and even 16-way headings are the rail's own) through segments in order: {straight: n} n straight pieces (2 tiles each, along a diagonal 2 x 2), {to: {x, y}} straight up to that point on the line ahead, {turn: "left"|"right", degrees: 90} curves (a multiple of 22.5; 45 and 90 are the usual turns). start snaps to the nearest rail end point for the heading. Each piece: name (straight-rail, half-diagonal-rail, curved-rail-a, curved-rail-b), position on the rail grid, direction, rails (items it takes: 1, 2 or 3). Also end {position, direction} to chain the next route from, segments (each one's start and end), rails (items in all), area. A 90-degree turn is 4 curves, 12 rails, and moves the track 13 tiles along and 13 across; 45 degrees is 2 curves, 6 rails, 9 along and 4 across; a U-turn puts the return track 26 tiles across. Arithmetic only: nothing is checked against the ground; build it with build_layout rails (check_only first). routes: up to 8 routes at once.`, inputSchema: railRouteSchema }, async (p) =>
    rpc("rail_route", railRouteSchema.parse(p), undefined, normalizeRailRoute));
  const trainStatusSchema = z.object({ ids: z.array(z.number().int().min(1)).min(1).max(32).optional(), at: position.optional(),
    area: areaInput.optional(), limit: z.number().int().min(1).max(32).optional(), full: z.boolean().optional(),
    surface: surfaceRef.optional() }).strict()
    .refine((p) => [p.ids, p.at, p.area].filter((v) => v !== undefined).length <= 1, { message: "give at most one of ids, at or area" });
  tools.registerTool("train_status", { description: "The force's trains (train, locomotive, wagon, schedule, station): all on the surface, ids, the train of the car at `at`, or those with a car in an area; lowest id first, at most limit (10; 32). Each: id, state (on_the_path, no_path, no_schedule, arrive_signal, wait_signal, arrive_station, wait_station, destination_full, manual_control, manual_control_stop), manual, speed (tiles/s), position (front car), cars in order (name, position, facing 0-15; a cargo wagon's cargo (largest 6), items and free_slots; a fluid wagon's fluid; a locomotive's fuel, fuel_items, burning_mj and no_fuel), cargo_items, heading_for {index, station}, schedule {current, records (station, waits), interrupts, group}, station {name, position} where it stands, path {to (stop), length, travelled, remaining} while it has one, signal it waits at, no_fuel (every locomotive dry), no_locomotive. full adds each record's wait conditions and the interrupts. Trains whose front car stands in uncharted land are only counted (uncharted).", inputSchema: trainStatusSchema }, async (p) =>
    rpc("train_status", trainStatusSchema.parse(p), undefined, normalizeTrainStatus));
  const trainHistorySchema = z.object({ train: z.number().int().min(1).optional(), station: z.string().min(1).optional(),
    limit: z.number().int().min(1).max(100).optional(), since_tick: z.number().int().nonnegative().optional() }).strict();
  tools.registerTool("train_history", { description: "What the force's trains did (train, station, lap time): the mod keeps the last 200 events itself, no polling of yours. rows (oldest first, the newest limit (20; 100)): event arrived (station, stop, cargo, items, fluid), departed (station, stayed_ticks, cargo), no_path (heading_for), destination_full, no_fuel (standing in automatic mode with every locomotive dry), manual; each with tick, train, position. laps: per train and station, arrivals, last_arrival_tick, average_lap_ticks (between arrivals) and average_stay_ticks (arrival to departure), over the events kept. Filter by train, station or since_tick.", inputSchema: trainHistorySchema }, async (p) =>
    rpc("train_history", trainHistorySchema.parse(p), undefined, normalizeTrainHistory));
  tools.registerTool("describe_prototype", { description: `Describe up to 10 item, entity, recipe, fluid or technology prototypes by exact name; auto tries entity, then item, recipe, fluid and technology. A name the game does not have comes back unknown with did_you_mean (the closest names it has; search_prototypes finds more). title and description: the game's English name and description, when the server has them (many items have no description). In auto, an item or building made by a recipe of the same name adds recipe (ingredients, products, energy: seconds at crafting speed 1, category, enabled). An entity gives energy (burner, electric or none), fuel_categories and fuel_inventory_size, mining_speed, crafting_speed, max_power_kw (the most it draws), drain_kw (what an electric machine draws even when idle, on top) and max_production_kw (a generator); an electric pole supply_area_distance (tiles from its centre: 2.5 powers a 5 x 5 square) and max_wire_distance (the longest copper wire to another pole); a resource its mining_time and mining_products; a fuel its fuel_value; an asteroid its max_health and resistances; an ammo item its category and damage per shot. An entity also gives directions (the directions it can be built facing: [0] when it cannot turn, [0, 4] for a steam engine, turbine or storage tank, which built facing south or west face north or east), slots (inventory sizes by role: fuel, burnt_result, chest, source, result, input, modules, ammo), stack_size (of the item that places it), hand_size for an inserter (items a swing, research bonus included), max_underground_distance for an underground belt (tiles from entrance to exit: 5 leaves four between) and fluid_ports facing north (per pipe connection: fluidbox, position from the entity's centre, direction it faces, target (where a pipe joining it stands), flow, production_type, filter, kind underground or linked).${inserterRate} A rail piece, train stop, signal or rolling stock adds rail: its grid (2), directions, centre parity per direction, ends and the placement rules (which side a stop or signal stands on); rolling stock adds joint_distance, connection_distance, max_speed, weight and fluid_capacity; placed_by_count is the items one placement takes. A fluid gives default_temperature, max_temperature and fuel_value; a technology what progression_status lists for it (prerequisites, science_requirements, science_count, unit_time_s, unlocks, modifiers, trigger) and researched.`, inputSchema: z.object({ names: z.array(z.string()).min(1).max(10), kind: z.enum(["auto", "entity", "recipe", "item", "fluid", "technology"]).default("auto") }).strict() }, async (p) => rpc("describe_prototype", p, undefined, localiseDescribe));
  tools.registerTool("search_prototypes", { description: "Find the exact names of items, buildings (entities an item places, and resources), recipes, fluids and technologies the game has, by words in the name (\"gear\" finds iron-gear-wheel) or in its English title. Every word must match; when none matches them all, names with the most words of three letters or more come back with partial: true. matches (best first, at most limit, default 20, up to 50): name, types (which kinds have that name) and title. total counts all matches; truncated: more than limit. Hidden prototypes (recycling recipes, internal items) are left out. Describe a match with describe_prototype.", inputSchema: z.object({ query: z.string().min(1).max(64), kind: z.enum(["any", "item", "entity", "recipe", "fluid", "technology"]).default("any"), limit: z.number().int().min(1).max(50).default(20) }).strict() }, async (p) => {
    const locale = prototypeLocale();
    const include = locale?.search(p.query, p.kind) ?? [];
    return rpc("search_prototypes", include.length ? { ...p, include } : p, undefined, localiseSearch);
  });
  tools.registerTool("progression_status", { description: "Researched technologies, what can be researched now, and what each unlocks (modifiers: its effects other than recipes, as {type, modifier}), with science_count units of unit_time_s seconds each at lab speed 1; a trigger technology names its trigger and a hint at the tool that completes it. queueable_after_queued: technologies whose unresearched prerequisites are all queued (queued_prerequisites), which queue behind them now. queue_eta_seconds: each queued technology's seconds and cumulative_seconds at the current labs' speed, one after another.", inputSchema: z.object({}).strict() }, async () => rpc("progression_status"));
  tools.registerTool("can_place", { description: "Check up to 24 placements without building, anywhere charted: the body need not go there. Each result keeps the request and gives can_place, the reason, overlaps_batch (indexes of overlapping placements in the batch), and what an inserter would pick up from and drop onto. direction is the one the game will build it facing: a steam engine asked for 12 faces 4, a chest any direction 0; then direction_warning {requested, will_face (absent when the game's answer is unknown), directions, note}. surface checks another planet or platform. Rails (any 2.0 piece by entity name: straight-rail, half-diagonal-rail, curved-rail-a, curved-rail-b, elevated pieces; the item is rail, placed_by and item_count say how many a piece takes) and train stops snap to the rail grid: position is where the game will build it, position_warning {requested, will_build_at} when that moved it, rail_ends (each end's position and the direction a train leaves through it) and tiles (the tiles the track crosses). Rolling stock needs a rail under it (NO_RAIL otherwise): on_rail, will_face (the rail heading it faces) and couples_with (the nearest car it may join).", inputSchema: z.object({ placements: z.array(position.extend({ name: z.string(), direction: z.number().int().min(0).max(15).optional() }).strict()).min(1).max(24), surface: surfaceRef.optional() }).strict() }, async ({ placements, surface }) => {
    try { return result(normalizeCanPlace(await (await bridge()).call("can_place", toolPayloads.canPlace(placements, surface)), placements)); }
    catch (error) { return failure(error); }
  });
  tools.registerTool("find_placement", { description: "Find valid placements near any charted point, nearest first for every type (a drill candidate's resource_coverage is data to compare); the body need not go there. Requests with input_target, output_target, or output_recipient_item require cardinal directions only: 0, 4, 8, 12. Each candidate's plan_steps go straight into queue_plan (with fuel inserts when fuel is given). A pumpjack drops no items: its candidates give fluid_connections. An empty result has a hint: change the request as it says. fluid picks what an offshore pump pumps (water, lava, ...); surface searches another planet.", inputSchema: z.object({ item: z.string(), preferred: position, radius: z.number().int().min(1).max(30).default(10), directions: z.array(z.number().int().min(0).max(15)).min(1).max(16).default([0, 4, 8, 12]), limit: z.number().int().min(1).max(24).default(8), input_target: position.optional(), output_target: position.optional(), output_recipient_item: z.string().min(1).optional(), belt_to_ground_type: beltToGroundType, fuel: items.optional(), fluid: z.string().min(1).optional(), surface: surfaceRef.optional() }).strict().refine((p) => !(p.output_target && p.output_recipient_item), "use output_target or output_recipient_item, not both").refine((p) => !(p.input_target !== undefined || p.output_target !== undefined || p.output_recipient_item !== undefined) || p.directions.every((direction) => direction % 4 === 0), { message: "targeted placement directions must be cardinal: 0, 4, 8, or 12", path: ["directions"] }) }, async (p, extra) => {
    try { return result(normalizePlacementSearch(await (await bridge()).call("find_placement", toolPayloads.findPlacement(p), extra?.signal), p.fuel)); }
    catch (error) { return failure(error); }
  });
  const mapSummarySchema = z.object({
    detail: z.enum(["aggregate", "full"]).default("aggregate"),
    flow_precision: z.enum(["five_seconds", "one_minute", "ten_minutes", "one_hour"]).default("one_minute"),
    flow_items: z.array(z.string().min(1)).max(32).optional(),
    flow_fluids: z.array(z.string().min(1)).max(32).optional(),
    activity_since_tick: z.number().int().nonnegative().optional(),
    include: z.array(z.enum(MAP_SUMMARY_SECTIONS)).max(MAP_SUMMARY_SECTIONS.length).optional(),
    items: z.array(z.string().min(1)).min(1).max(32).optional(),
    surface: surfaceRef.optional(),
  }).strict().refine((p) => p.items === undefined || (p.include ?? []).includes("stockpiles"),
    { message: "items filters the stockpiles section: include stockpiles", path: ["items"] });
  tools.registerTool("map_summary", { description: "Detailed graph of the charted own factory on the body's surface, or the surface named (\"all\" sums flows over every surface): machine groups, flow rates, connections, line counts and character transfers. Prefer factory_status for routine reads. include adds capped sections: stockpiles, sites, patches (with factory_status's minutes_left, remaining_fraction or yield_percent), power (factory_status's power rows for every network), problems (problems_by_status counts every problem machine by status), flows_all. stockpiles: a row per item with its total and largest holders; each holder has entity (prototype name), kind (chest, machine_output, belt: a connected belt run located at its fullest belt, or character: the body's main inventory while it stands on that surface, counted in total too), position and count. items (1-32 item names, every quality, needs include stockpiles) limits stockpiles to those items, a row each (total 0 when nothing holds one), and joins belt runs only through belts carrying them; with stockpiles as the only section, aggregate detail and no flow_items, flow_fluids, activity_since_tick or surface \"all\", it reads stock alone, far faster, and returns no factory (skipped: [\"factory\"]). Reading is not reach.", inputSchema: mapSummarySchema }, async (p, extra) => {
    try { return result(normalizeMapSummary(await (await bridge()).call("map_summary", mapSummarySchema.parse(p), extra?.signal))); }
    catch (error) { return failure(error); }
  });
  const productionRequirementsSchema = z.object({
    targets: z.record(z.string(), z.number().positive()).refine((value) => Object.keys(value).length >= 1 && Object.keys(value).length <= 16, "targets must contain 1-16 entries").optional(),
    technology: z.string().min(1).optional(), location: z.string().min(1).optional(),
    recipe_choices: z.record(z.string(), z.string()).optional(), planet: z.string().min(1).optional(),
    flow_precision: z.enum(["five_seconds", "one_minute", "ten_minutes", "one_hour"]).default("one_minute"),
    per_minute: z.boolean().optional(), fuel: z.string().min(1).optional(),
  }).strict().superRefine((value, ctx) => {
    const modes = Number(value.targets !== undefined) + Number(value.technology !== undefined) + Number(value.location !== undefined);
    if (modes !== 1) ctx.addIssue({ code: "custom", message: "provide exactly one of targets, technology, or location" });
    if ((value.per_minute || value.fuel !== undefined) && value.targets === undefined) ctx.addIssue({ code: "custom", message: "per_minute and fuel plan rates for targets only" });
    if (value.fuel !== undefined && value.per_minute !== true) ctx.addIssue({ code: "custom", message: "fuel applies only with per_minute true" });
  });
  tools.registerTool("production_requirements", { description: 'Expand item targets, a technology, or a space location into recipes, raw materials and prerequisites: each recipe row\'s recipe_executions and craft_time_seconds_per_execution, and total_craft_time_seconds_at_speed_1. Input: {"targets":{"automation-science-pack":10}}, {"technology":"automation"} or {"location":"solar-system-edge"}. Each raw material lists roots: the planets and ways it is gathered; unobtainable lists those found nowhere. planet plans for that planet (default the body\'s) and names recipes its conditions forbid. With per_minute true, targets are units per minute and rates gives, from live prototypes, each stage\'s machines per tier (count, fuel per minute in fuel, default coal, or electric kW), the drills each raw resource needs, and what one belt of each tier carries: {"targets":{"iron-plate":30},"per_minute":true}. Each stage and raw row also sets that demand against what stands on the planned surface (the planet\'s, else the body\'s): standing_per_min (measured last-minute rate of your own lines making it; they may already feed other consumers; a line counts only under its recipe\'s or resource\'s first product, so other products show only in made_per_min), standing_lines, standing_max_per_min (the nameplate of those lines at full duty from prototypes, normal quality, built-in and researched productivity, no modules or beacons; absent when that of any member is unknown), short_per_min = max(0, demand - standing_per_min), and made_per_min (all of it the surface made in the last minute: hand-crafting, byproducts and machines outside lines included). A technology or location target\'s time_estimate has bottleneck_seconds at the observed pack output, lab_seconds_at_speed_1 (the missing technologies\' remaining units x unit_time_s, which each missing technology row carries) and lab_seconds at the current labs\' speed (only while labs progress); packs: each remaining pack\'s observed made_per_min beside lab_use_per_min, what the labs draw of it at full speed over the closure. A recipe another undoes (barrel fill and empty) is no route while another makes the item. Refusals: RECIPE_CHOICE_NEEDED (several recipes make a product: recipe_choices names one) and NO_UNLOCKED_ROUTE (names the technologies that unlock its recipes).', inputSchema: productionRequirementsSchema }, async (p) => {
    try { return result(normalizeProductionRequirements(await (await bridge()).call("production_requirements", toolPayloads.productionRequirements(p)))); }
    catch (error) { return failure(error); }
  });
  tools.registerTool("plan_status", { description: "Read one plan by plan_id, or wait up to timeout_seconds (at most 25 s, the default, so it returns within one code-mode call) for its progress or end. Waiting never cancels work. While a step runs, diagnostics has supply (stage: get_items, auto_supply, target or before_supply; what it is fetching, its phase and shortfall) and crafting {recipe, count, queue_s: hand-crafting seconds still queued}; a PLAN_BUDGET_EXCEEDED outcome carries the same supply and crafting, and queued hand-crafts keep running. walk_s, tiles and craft_wait_s: the plan's seconds and tiles walking and its seconds waiting on hand-crafts. satisfies_chain: true on a partial plan whose last step's insert only met a full target (TARGET_CAPACITY), so a plan after it still runs. human_control: true means a human held the body: delayed, not failed. queued_tick, started_tick and finished_tick: when it was queued, first started and ended. The last 100 ended plans stay readable: once a plan's full record is pruned (5 minutes after it completed, 30 after it failed) it answers summary_only: true with its status, ticks, steps and failure {step, action, status, code, error}.", inputSchema: planStatusSchema }, async (input, extra) => {
    try {
      const p = planStatusSchema.parse(input);
      const value: any = await waitForPlanStatus(await bridge(), p.plan_id, p.wait_until, p.timeout_seconds * 1_000, extra?.signal);
      if (value.observation) value.observation = normalizeObservation(value.observation);
      const terminal = ["completed", "partial", "failed", "cancelled"].includes(value.status);
      return result(normalizePlanDiagnostics({ ...value, terminal, summary: planStatusSummary(value, terminal),
        next_action: terminal ? null : nextEventAfter(value.source_tick),
      }), value.status === "failed" || value.status === "cancelled");
    } catch (error) { return failure(error); }
  });
  const factoryStatusSchema = z.object({
    since_tick: z.number().int().nonnegative().optional(),
    sections: z.array(z.enum(FACTORY_STATUS_SECTIONS)).min(1).max(FACTORY_STATUS_SECTIONS.length).optional(),
    surface: surfaceRef.optional(),
  }).strict();
  tools.registerTool("factory_status", { description: "Factory read on the body's surface or surface. sections picks parts: lines, problems, power, stock, research, body, patches, logistics (robot networks; read only when named), platforms (one line per space platform), elsewhere (one line per other surface with buildings) and alerts (absent while the game shows none). since_tick returns only lines and problems changed since then, elsewhere problems included; elsewhere line counts and power stay current. unread_sections: sections deferred by the tick budget; read those next. lines: state (running, starved, output_full, depleted, no_fuel, no_power, frozen, no_heat, disabled, idle), rate, cause, cause_position and position; lines lists at most 10, worst first, and line_counts {total, running, self_sustaining, hand_fed, by_state {state: n}} counts every line. drop_blocked: an output_full machine's own drop target, drop_into (an entity name, or ground), takes no more; outlet_no_fuel: the dry burner inserter emptying the full machine; a fluid cause's meets: the other fluid its inlet's connection holds; degraded: a running line's worst member problem; hand_transfers: served by hand twice or more in ten minutes, so not yet automated; hand_seconds: body time that hand service took; max_per_min: full-duty output with bonuses (absent if a member's is unknown); share_10m: the share of the last ten minutes in each state, present unless it was running nearly all of it; fuel_s: its lowest burning member's fuel left at the measured burn (0 when one is out); a no_power line names network_id. feed (at most three rows a read; omitted_feeds counts the rest) names the inserters that drop into a starved or no_fuel machine: feeders, missing, class (inserter_bound: the item is at a working inserter's pickup; foreign_item: no pickup has it and one holds only items the machine uses for neither recipe nor fuel; source_empty: no pickup has it; absent: not known) and the inserter that decided it. problems: problem machines with their own status (research_idle: labs stand still because no research is running); own buildings destroyed in the last five minutes come first, with killed_by when the game names it. power: by source, with sustained_w; a row short of power (satisfaction under 1) has supply_states (the generating lines on its network, stalled first) and add_to_cover with both ways to cover the deficit (steam: steam_engine, plus the boiler and offshore_pump the surface's engines need beyond those standing anywhere on the surface (a pump feeding chemistry counts too), no offshore_pump where its tiles give no water; solar where the sun gives power: solar_panel, accumulator), for you to choose. body has free_slots; running_speed (tiles/s); share_10m/share_60m state/phase fractions of denominator_ticks (60/s), with observed coverage and window ticks. stock: see fifo queued_demand and short_by in queue_plan. research (once there is a lab): labs count, working and summed speed; for the current research unit_time_s, packs_per_minute_needed to keep every lab busy, packs_per_minute_made (last minute, every surface, hand-crafting included) and eta_seconds at full lab speed with lab productivity; labs.starved_by: {pack: labs lacking it} and labs.starved_at (positions; filtered_out_by: an inserter whose filter bars that pack). patches: the four nearest resource patches with their outline (bbox: left_top, right_bottom), omitted_patches counting the rest (map_summary include patches lists more); once mined, minutes_left (from chunk re-reads a minute or more apart, so it lags the mining) and remaining_fraction, or yield_percent for an infinite resource. alerts: the game's own alerts, one row per type, with count and the newest one's entity and position. During a benchmark, trial gives the clock (remaining_seconds; final_window_in_seconds until the last five minutes, whose raw input rate breaks ties) and the score so far: research and made count since GO; raw_since_go is total raw input, not that final rate.", inputSchema: factoryStatusSchema }, async (p) => {
    try {
      const value = normalizeFactoryStatus(await (await bridge()).call("factory_status", factoryStatusSchema.parse(p)));
      return result({ ...value, summary: factoryStatusSummary(value) });
    } catch (error) { return failure(error); }
  });
  const activityLogSchema = z.object({ since_plan_id: z.number().int().nonnegative().optional(), limit: z.number().int().min(1).max(64).default(16),
    changes: changesSchema.optional() }).strict();
  tools.registerTool("activity_log", { description: `What the body did: recent plan outcomes, oldest first, each with source (pilot, upkeep or package:<id>), status, a short summary, walk_s, tiles and craft_wait_s (as plan_status) and, when it ended with a failure reason, detail: that reason in full (up to about 800 bytes) (repeat: n when the step that ended it failed with the same code at the same action and target n times in a row; the mod keeps the count); cancels (with who asked), blueprint changes and the strategist's ledger research (origin ledger/r<revision>, with append additions/skips or replacement intent and resulting queue/active research); plus the queue status of the strategist's packages (with a package's verify metrics and, once measured, verification: status verified or unmet, each metric's measured values and met, or not_measured with reason when its plan failed or was cancelled; every queued package's plan_ended_tick and plan_status once its plan ended; footprint_changed: at least count changes to own buildings in a package's area after its source_tick, with up to three journal rows, read as it was queued; a fact, it was queued anyway) and of its research. changes {since_tick, area {left_top, right_bottom}, surface, limit} adds the change journal: the last 200 changes to own buildings, oldest first by tick (op built, removed, rotated (flips too), changed or died; name, or action for a plan step's change; by: pilot, package:<id> or upkeep with plan_id, human, robot, platform or script, and for died what killed it; position, or count and area for rows merged from the same op, name and actor); omitted counts matches beyond limit. A build package's ${VERIFY_RULE}.`, inputSchema: activityLogSchema }, async (p) => {
    try {
      const value = normalizeActivityLog(await (await bridge()).call("activity_log", activityLogSchema.parse(p)));
      const dir = runDir();
      const queue = dir ? readPackageQueue(dir) : null;
      const packages = Object.entries(queue?.packages ?? {}).slice(-16)
        .map(([package_id, record]) => ({ package_id, ...record }));
      const entries: any[] = value?.entries ?? [];
      // Plan outcomes, and rows of another kind (cancel, blueprint) without a status.
      const last = entries.at(-1);
      const lastText = !last ? "" : last.kind === undefined
        ? `plan ${last.plan_id} ${last.summary ?? ""}${typeof last.repeat === "number" ? ` (${last.code} ${last.repeat} in a row)` : ""}`
        : last.kind === "cancel" ? `cancel by ${last.origin} (${last.cancelled_count} cancelled)`
        : last.kind === "research" ? `research by ${last.origin}: ${last.error ?? (last.mode === "replace"
          ? `replaced queue: ${luaArray(last.research_queue ?? []).join(", ") || "empty"}`
          : `queued ${luaArray(last.technologies ?? []).join(", ") || "nothing new"}`)}`
        : `${last.kind} ${last.action ?? ""} ${last.name ?? ""}`;
      return result({ ...value, ...(packages.length ? { packages } : {}), ...(queue?.research ? { research: queue.research } : {}),
        summary: `${entries.length} row${entries.length === 1 ? "" : "s"}${last ? `; last: ${lastText.trim()}` : ""}`
          + (value?.changes ? `; ${value.changes.rows.length} change${value.changes.rows.length === 1 ? "" : "s"}` : "") });
    } catch (error) { return failure(error); }
  });
  tools.registerTool("next_event", { description: "Wait up to timeout_seconds (at most 25 s, so it returns within one code-mode call; with since_tick a timeout loses nothing: call again with the same since_tick) for the next thing to act on: plan_ended (with the plan's step outcomes and inventory change, and walk_s, tiles and craft_wait_s: its walking and hand-craft waiting; an outcome's repeat: n says the same code ended that action at the same target n times in a row; a SUPPLY_SHORTFALL outcome's recent_draws lists the newest plans that took its missing items from own chests, machine outputs or belts (from stores) or ended carrying fewer (from inventory), with count, source, plan_id and tick), research_finished, queue_empty, new_problem, watch_fired, train_stopped (train_events: own trains that stopped with no_path (heading_for), destination_full or no_fuel, with train, position and tick; they ride along with other events too), entities_lost (own buildings destroyed: losses with name, position, surface, count, tick and killed_by {name, type, force} when known; losses after since_tick, or after the call started, also ride along on any other event), package_failed, package_verified or package_unmet (a package's verify metrics measured 2 minutes after its plan ended: plan_status, metrics with each declared metric's measured values and met, measured_tick; reason when nothing could be measured), orders_changed, human_hold_started, human_hold_ended, rocket_ready, rocket_launch_ordered (launch pressed), rocket_launched (the rocket left the silo), cargo_delivered (a pod landed on a platform; one landing on a planet only rides along in space_events), platform_state_changed, platform_arrived, travel_phase, body_surface_changed, or timeout. body: packages_open (ledger packages not yet ended, live) and, while the FIFO is empty, idle_since_tick and idle_seconds. new_problem rows carry factory_status's feed facts, and its summary states the first two. Plain backpressure (an output full, waiting for a slower consumer) never wakes new_problem; it still shows in factory_status and rides along on other new_problem wakes. watch_fired lists your watches (set_watch) that crossed their threshold: id, condition, surface, value, tick; firings read beside another event come along in its watches. For plan_ended, status is the native plan outcome; read_status describes completion, cancellation or failure of this wait. Cancelling the wait leaves physical plans unchanged. Without since_tick an already empty queue returns queue_empty at once; with since_tick, a plan end, research, problem, watch firing, loss, rocket, platform or travel event or package failure or verify outcome after that tick returns at once.", inputSchema: nextEventSchema }, async (input, extra) => {
    try {
      const value = await waitForEvent(await bridge(), nextEventSchema.parse(input), {
        ordersChanged: orders.changed,
        packageFailures: () => { const dir = runDir(); return dir ? packageFailures(dir) : []; },
        packageVerifications: () => { const dir = runDir(); return dir ? packageVerifications(dir) : []; },
        packagesOpen: (state) => { const dir = runDir(); return dir ? packagesOpen(dir, state) : null; },
        delivery: failureDelivery, role,
      }, extra?.signal);
      const readStatus = value.event === "cancelled" ? "cancelled" : "completed";
      // Aboard a platform the body cannot take physical work: that fact replaces the idle cue.
      const body = value.body as { state?: string; platform_name?: string } | undefined;
      const aboard = body?.state === "aboard_platform" ? `the body is ${bodyAway({ body })}` : undefined;
      return result({ ...value, status: value.event === "plan_ended" ? value.status : readStatus,
        read_status: readStatus, terminal: true, summary: eventSummary(value, role, { cue: idleCue, aboard }), next_action: null });
    } catch (error) {
      const failed = failure(error);
      return { ...failed, structuredContent: { ...failed.structuredContent, read_status: "failed" } };
    }
  });
  tools.registerTool("build_layout", { description: `Build a layout given as offsets (dx, dy) from an anchor, or from a site the mod finds (near a point, on a resource, near water): entities with direction, recipe, starting items (insert), mirror, belt_to_ground_type (input|output) for underground belts and settings (inserter filters, splitter priorities, chest limits, set as each is built), plus belt, pipe and power connections. The mod checks every placement, fails with nothing placed when an item cannot be had, fetches or crafts the whole bill before the first placement (what the inventory has no room for, at its step), clears trees and rocks, walks and builds; a placement that fails leaves the rest placed, and one its approach could not reach for where the body stood (BODY_ON_CONVEYOR, START_COLLISION) is retried once after the last. mode ghosts places ghosts instead: orders only, built by construction robots of a roboport network or a worn personal roboport, else by build_ghosts. With platform it marks ghosts on that space platform from an anchor relative to its hub, plus foundation tiles (tiles, tile_rects; each touches foundation), and the hub builds them from its own items; the body stays put. site.near_liquid picks water, lava, heavy-oil or ammoniacal-solution; a dry run may name surface to check another planet or platform.${groundNote}${enclosedNote}${dryRun} supply_route_estimate: per-step shared supply travel bounds. A dry run fails ITEM_UNOBTAINABLE naming an item the body neither carries nor can obtain now; recipe_locked: unresearched recipes, not a failure.${dryAnswer}${dryReport}`, inputSchema: layoutSchema }, async (p, extra) => {
    try { return await step("build_layout")(layoutSchema.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  // Route failures and pipe segments: facts and arithmetic, never a fix.
  const routeReport = " via: up to 8 waypoints you choose, passed in order with a piece on each, each leg its own search;"
    + " max_length (tiles, an underground hop counting its span; poles for power) bounds the whole route. When no route"
    + " fits, the result fails with code ROUTE_TOO_LONG (min_length: the shortest route's tiles, with via counting earlier"
    + " legs as routed, or with lower_bound: true the least it needs: the search budget ended first, legs after the failed"
    + " one count their Manhattan tiles, or poles by wire reach; limit: max_length), ROUTE_BLOCKED (nothing reachable meets"
    + " the end; when the search ran, closest, the reached tile nearest it, and remaining, its Manhattan tiles to the end;"
    + " power: at, the pole position that takes no pole) or SEARCH_BUDGET (the search spent its budget: explored tiles,"
    + " closest, remaining); with via, leg is the via index the failed leg ends at (the via count for the leg to `to`)."
    + " A pipe route lists fluid_segments [{extent: the larger side, in tiles, of the bounding box of the segment it makes,"
    + " hops included: its pieces and every standing segment a piece connects to (standing: how many;"
    + " standing_uncharted: those reaching uncharted ground, not counted); limit: the game's pipeline extent;"
    + " over_extent: true when extent exceeds limit}].";
  tools.registerTool("connect_entities", { description: `Connect two points with belts, pipes or power poles, up to 200 pieces. An end is an existing belt, pipe, pole or machine, or a free tile (bare ore counts as free). Belts and pipes go underground past obstacles; fluid picks the machine port. The body fetches the pieces, walks and builds.${dryRun}${routeReport} A belt route's dry run also lists ${joinReport}. A dry run's materials bills the pieces as build_layout's does.`, inputSchema: routeSchema }, async (p, extra) => {
    try { return await connectRoute(routeSchema.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  tools.registerTool("blueprint_list", { description: "The blueprints stored for this run, with size and entity count.", inputSchema: z.object({}).strict() }, async () => rpc("blueprint_list"));
  tools.registerTool("blueprint_describe", { description: "One stored blueprint (names are case-sensitive): its entities with offsets dx/dy relative to the blueprint origin, the origin, size and item cost.", inputSchema: named }, async (p, extra) => rpc("blueprint_describe", named.parse(p), extra?.signal));
  tools.registerTool("blueprint_export", { description: "A stored blueprint as a string for the notebook. It is never imported back.", inputSchema: named }, async (p) => rpc("blueprint_export", named.parse(p)));
  tools.registerTool("blueprint_place", { description: `Build a stored blueprint at a position, turned (direction 0, 4, 8, 12) or flipped. Names are case-sensitive. position places the blueprint origin: dx/dy are relative to the blueprint origin returned by capture/describe. mode hand: the body builds it like build_layout; pole copper wires between its own poles are remade by the poles' own connection as they are built (wires_ignored counts them), and it refuses circuit or power-switch wires, quality, tiles or grid snapping (use ghosts).${groundNote} mode ghosts: ghosts for construction robots (a ghost is only an order: a roboport network's robots build it from the network's storage, and with a personal roboport worn (queue_plan's equip) the robots the body carries build it from the body's inventory; build_ghosts builds it by hand); when fewer land than the blueprint holds, missing_ghosts lists those with none {name, x, y, blocked_by, or uncharted: true where the land is not charted} and missing_ghost_count counts them; platform: ghosts on that space platform, position relative to its hub.${dryRun} A dry run lists collisions, missing items, items the body cannot obtain now (unobtainable; not ok in hand mode), unresearched recipes (recipe_locked, not a failure) and, in hand mode, build_layout's supply_route_estimate; the nearest free position (none where its pipes would join two fluids: free_reason names the pipe); where the blueprint fits (there or at the free position) also ${oreReport}, ${fluidReport} and ${joinReport}.${portFluidReport}`, inputSchema: placeBlueprintSchema }, async (p, extra) => {
    try { return await step("blueprint_place")(placeBlueprintSchema.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  tools.registerTool("place_tiles", { description: `Lay landfill, stone path, concrete, foundation or ice platform from the inventory over an area or a list of positions (at most 1,024 tiles), nearest first, walking along. Tiles that already have it are skipped; tiles the item cannot cover are named with the item to use.${dryRun} A dry run says how many items it needs.`, inputSchema: tilesSchema }, async (p, extra) => {
    try { return await step("place_tiles")(tilesSchema.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const platformStatusSchema = z.object({ platform: platformSelector.optional(), detail: z.enum(["compact", "full"]).default("compact") }).strict()
    .refine((p) => p.detail === "compact" || p.platform !== undefined, { message: "detail full reads one platform: name it", path: ["platform"] });
  tools.registerTool("platform_status", { description: "Your space platforms: state, location, trip (from, to, how far along), speed, paused, schedule, hub free slots and requests. detail full (one platform) adds its thrusters, foundation rows, hub contents and requests, entities with recipes and filters, and ghosts.missing: what its ghosts still need that the hub lacks, to send up by rocket; turrets (every one, by name, with ammo held and no_ammo) and thrusters.by_name are never capped; damage adds the health its entities miss; trip: own entities lost since its last departure.", inputSchema: platformStatusSchema }, async (p, extra) => {
    try {
      const value = normalizePlatformStatus(await (await bridge()).call("platform_status", platformStatusSchema.parse(p), extra?.signal));
      return result({ ...value, summary: platformStatusSummary(value) });
    } catch (error) { return failure(error); }
  });
  // Watches are reads: each role keeps its own (the mod scopes them by role).
  const watchCondition = z.discriminatedUnion("kind", [
    z.object({ kind: z.literal("rate_below"), item: z.string().min(1), per_min: z.number().positive() }).strict(),
    z.object({ kind: z.literal("consumption_above_production"), item: z.string().min(1) }).strict(),
    z.object({ kind: z.literal("line_below"), line: z.union([z.number().int().positive(), position]), per_min: z.number().positive() }).strict(),
  ]);
  const setWatchInput = z.object({ condition: watchCondition, surface: surfaceRef.optional() }).strict();
  const clearWatchInput = z.object({ id: z.number().int().positive().optional(), all: z.literal(true).optional() }).strict()
    .refine((p) => (p.id === undefined) !== (p.all === undefined), { message: "give id or all: true" });
  tools.registerTool("set_watch", { description: "Be woken by next_event when a rate crosses your threshold, instead of reading factory_status to notice. condition {kind:\"rate_below\", item, per_min}: the force's production of that item (all qualities) or fluid on the surface (default the body's), per minute over the last minute, is below per_min; {kind:\"consumption_above_production\", item}: the force consumes more of it there than it makes; {kind:\"line_below\", line, per_min}: a factory_status line (its id, its position, or a member machine's position) makes less than per_min. Checked from rates the mod already keeps, 16 watches (of all roles) each half second, so every half second to a few seconds. A watch arms once its value is on the safe side (armed: false while it is already past the threshold), fires once when crossed (next_event watch_fired: id, condition, surface, value, produced_per_min for consumption, tick), and re-arms after 60 s at least 10% clear (production at least 1.1 times consumption). Each role keeps its own, at most 16; the same kind on the same item or line and surface replaces the threshold and keeps its id. Returns the watch with its value now and all your watches (line_gone: that line no longer exists).", inputSchema: setWatchInput }, async (p) =>
    rpc("set_watch", { role, ...setWatchInput.parse(p) }, undefined, (value) => {
      const watches = normalizeWatches(value);
      const watch = watches?.watch;
      return { ...watches, summary: watch ? `watch ${watch.id} ${watches.replaced ? "replaced" : "set"}, ${watch.armed ? "armed" : "not armed: already past the threshold"}; value ${watch.value ?? "unread"}/min; ${watches.watches.length} of ${watches.limit} watches` : "watch set" };
    }));
  tools.registerTool("clear_watch", { description: "Remove one of your watches (id) or all of them (all: true). Returns the ids cleared and the watches left; firings already made still come through next_event.", inputSchema: clearWatchInput }, async (p) =>
    rpc("clear_watch", { role, ...clearWatchInput.parse(p) }, undefined, (value) => {
      const watches = normalizeWatches(value);
      return { ...watches, summary: `cleared ${watches?.cleared?.length ?? 0}; ${watches?.watches?.length ?? 0} watches left` };
    }));
  if (surface === "read-only") return;
  tools.registerTool("get_items", { description: "Get count of an item into the inventory: from the nearest own chest, machine output, loose items at a drill's drop position or belt, else by smelting ore in an own furnace or crafting it with its intermediates, else by hand-gathering a raw resource, also one own drills mine when none of their output can be taken now. It takes from at most 6 sources an item (one found empty on arrival does not count) and smelts only in the nearest idle furnace no own inserter or loader serves. A shortfall row may carry untried_holders (holders left at that cap: kind, x, y, count), rejected_furnaces (name, x, y, reason) and inventory_full with free_slots (nothing was looked for while the inventory had no room). Hand-crafting queues at most 100 crafts a round and 10 rounds an item (1000 crafts); a count past that ends short and the result names the cap. The result names any shortfall and when more is expected, and crafted_s: the hand-crafting seconds it queued. craft: false takes, smelts and gathers only, never hand-crafts: what that leaves short ends SUPPLY_SHORTFALL with hand_craft {total_s, items}, the bill hand-crafting it would take.", inputSchema: z.object(getItemsFields).strict() }, async (p, extra) =>
    runPlan({ steps: [{ action: "get_items", ...p }] }, extra?.signal, "get_items"));
  tools.registerTool("walk_to", { description: "Walk to a point. exact stops within 1 tile; vicinity stops anywhere within arrival_radius. Other actions walk to their targets by themselves.", inputSchema: walkInput }, async (p, extra) => task("walk_to", "walk_to", toolPayloads.target(p), extra?.signal));
  tools.registerTool("mine", { description: "Mine the entity or resource at a position, count times; on trees or rocks count mines the nearest ones. target_kind picks natural or owned where both overlap; owned picks up your own building with its contents when they fit. A result with drill_produced: true means own drills also mine it: their output is there to take, and hand-mining adds to what they mine. With no room for what it yields it fails INVENTORY_FULL.", inputSchema: position.extend({ count: z.number().int().min(1).max(200).default(1), target_kind: z.enum(["natural", "owned"]).optional(), allow_fluid_loss: z.boolean().default(false), expected_name: z.string().min(1).optional(), observed_tick: z.number().int().nonnegative().optional() }).strict() }, async (p, extra) => task("mine", "mine", toolPayloads.mine(p), extra?.signal));
  tools.registerTool("pickup_items", { description: "Pick up one item stack from the ground, or take count items riding a plain belt tile. The whole count must fit in the inventory or nothing is taken; nothing is created; a belt tile that runs dry, or is still short after 30 s in reach, ends the step with the count actually picked up. Picking takes every stack within reach: a gain above count is reported as surplus (hand-crafted output never counts). GROUND_STACK_CHANGED: the observed stack is gone or changed (the stacks within a tile are listed); PICKUP_COUNT_MISMATCH: it vanished while the inventory gained less than count.", inputSchema: position.extend({ item: z.string().min(1), count: z.number().int().min(1).max(10000) }).strict() }, async (p, extra) => task("pickup_items", "pickup", toolPayloads.pickup(p), extra?.signal));
  tools.registerTool("place_entity", { description: 'Place one item at a position; the same entity already there counts as placed. auto_supply (default on) fetches or crafts it first; trees and rocks in the way are cleared; insert puts starting items in. Use name, never item: {"name":"wooden-chest","x":1.5,"y":2.5}. Optional input_target/output_target must match what an inserter picks from and drops into. Underground belts take belt_to_ground_type input|output; mirror flips refineries and chemical plants. A rail piece goes by its entity name (curved-rail-a takes 3 rails) and snaps to the rail grid; a locomotive or wagon goes on a rail facing direction (the nearer of the two headings of the rail) and couples to a car 7 tiles away on the same track; its result names the train and its cars. Fuel goes into a locomotive with insert_items.' + groundNote + enclosedNote, inputSchema: position.extend({ name: z.string(), direction: z.number().int().optional(), input_target: position.optional(), output_target: position.optional(), belt_to_ground_type: beltToGroundType, mirror: z.boolean().optional(), insert: items.optional(), auto_supply: z.boolean().optional() }).strict() }, async (p, extra) => task("place_entity", "place", toolPayloads.place(p), extra?.signal));
  const craftInput = z.object({ recipe: z.string(), crafts: z.number().int().min(1).max(100), wait_for_completion: z.boolean().optional() }).strict();
  tools.registerTool("craft_items", { description: 'Queue a hand-craft: {"recipe":"iron-gear-wheel","crafts":2}. The body keeps working while it crafts, and a later step that needs the item waits for it; wait_for_completion: true waits here. CRAFT_OUTPUT_BLOCKED ends a wait when native crafting cannot deliver into inventory; accepted crafts, carried product deltas and retained queue entries are reported, and the FIFO is free for inventory transfers. A craft that starts nothing fails MISSING_INGREDIENTS (missing lists them) or NOT_HAND_CRAFTABLE (the recipe\'s category is not a hand one).', inputSchema: craftInput }, async (p, extra) => task("craft_items", "craft", toolPayloads.craft(p), extra?.signal));
  const insertInput = z.object({ ...insertFields, auto_supply: z.boolean().optional() }).strict().superRefine(issue(insertIssue));
  tools.registerTool("insert_items", { description: 'Put items from the inventory into the entity at x, y, or the same items into each of up to 32 targets: a list of positions, or {"name":"stone-furnace","near":{"x":0,"y":0},"radius":10}. per_target names what each target gets. inventory puts them into that inventory (such as modules or fuel) instead of where the game routes them; a wrong one lists the building\'s. auto_supply (default on) fetches missing items first, in one trip. A partial insert reports what is left; inventory_full: true when auto_supply found the inventory full. A locomotive takes its fuel this way (the game routes fuel to its fuel slots), a cargo wagon its cargo.' + enclosedNote, inputSchema: insertInput }, async (p, extra) => {
    try { return await task("insert_items", "insert", toolPayloads.insert(insertInput.parse(p)), extra?.signal); }
    catch (error) { return failure(error); }
  });
  tools.registerTool("extract_items", { description: "Take the named items, or everything when items is omitted, out of the entity at a position. inventory picks one of its inventories (output by default, a chest's contents); the result lists the ones it has. Taking nothing fails INVENTORY_FULL (no room for any of it) or NOTHING_TO_TAKE (it held none).", inputSchema: position.extend({ items: items.optional(), inventory: inventoryRole.optional() }).strict() }, async (p, extra) => task("extract_items", "extract", toolPayloads.extract(p), extra?.signal));
  const configureInput = z.object(configureFields).strict().superRefine(issue(settingsIssue));
  tools.registerTool("configure_entity", { description: "Set what you would set in a building's window: inserter filters, mode and stack size, splitter priorities and filter, a chest's slot limit or storage filter (null clears), an asteroid collector's chunk filters, a rocket silo's auto_requests. The body walks there; with platform it sets that platform's entity without the body. It changes only what you name and returns the settings as they now are; repeating it changes nothing. A train stop takes station {name, trains_limit (null: none), priority (0-255, default 50)}.", inputSchema: configureInput }, async (p, extra) => {
    try {
      const parsed = configureInput.parse(p);
      // A platform entity is its platform's window: one RPC, no body, no FIFO.
      if (parsed.platform !== undefined) return await remote("configure_entity", parsed, (value) =>
        `configured the ${value?.entity?.name} on platform ${parsed.platform}: ${value.changed.join(", ") || "nothing changed"}`,
      normalizeConfigured);
      return await step("configure_entity")(parsed, extra?.signal);
    } catch (error) { return failure(error); }
  });
  const wireInput = z.object(wirePolesFields).strict();
  tools.registerTool("wire_poles", { description: "String a copper wire between two own electric poles that stand (from, to: their positions), or take one down (remove: true), as a player does with the copper wire tool: the body walks within reach of the first pole, then of the second. It joins poles already on one network too (a second path; build connect power only routes new poles). Wires cost no item. The wire must be within both poles' wire reach, the shorter of their maximum wire distances. Outcome: code WIRED, UNWIRED, ALREADY_WIRED or NOT_WIRED (nothing to do; repeating it changes nothing), from and to {name, position, network} as they are after, distance, max_wire_distance, from_wires and to_wires (copper wires each pole has). Fails before any walk with NO_POLE, SAME_POLE or WIRE_TOO_LONG; WIRE_REFUSED when the game kept them apart. Also a plan step: {\"action\":\"wire_poles\", from, to, remove?}.", inputSchema: wireInput }, async (p, extra) => {
    try { return await step("wire_poles")(wireInput.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const scheduleInput = z.object(trainScheduleFields).strict().superRefine(issue(trainScheduleIssue));
  tools.registerTool("set_train_schedule", { description: `Set a train's schedule (train, schedule, station, locomotive, interrupt): the train by train (its id, from train_status) or x, y (one of its cars). records replace its stops in order: {station (a stop's name), wait (wait conditions, e.g. {"type":"full"}, {"type":"empty"}, {"type":"inactivity","ticks":300}, {"type":"time","ticks":1800}, {"type":"item_count","condition":{"first_signal":{"type":"item","name":"iron-ore"},"comparator":">","constant":1000}}, {"type":"fuel_item_count_any","condition":{...}}; compare_type "or" joins a condition to the one before it, "and" (default) binds tighter), temporary?}. interrupts replace its interrupts: {name, conditions, targets (records), inside_interrupt?}, e.g. low fuel sends it to a fuel stop. group joins a train group by name (false leaves it). mode automatic or manual. go_to heads for record n (1-based). A train with no locomotive fuel stands still: put fuel in with insert_items. The game reads the schedule back; what it does not keep as asked fails SCHEDULE_REJECTED with the old schedule restored. As in the game, a train's window opens from anywhere (the map): no walk, the step runs at once in its turn in the queue. Outcome: code SCHEDULE_SET or SCHEDULE_UNCHANGED, changed, train (its train_status row with full schedule). Also a plan step: {\"action\":\"train_schedule\", ...}.`, inputSchema: scheduleInput }, async (p, extra) => {
    try { return await step("train_schedule")(scheduleInput.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const coupleInput = z.object(coupleFields).strict();
  tools.registerTool("couple_rolling_stock", { description: "Couple a locomotive or wagon (x, y: the car) to the cars at its ends, or with connect false uncouple it (train, wagon, locomotive): the body walks within reach first. side front, back or both (default). Cars placed 7 tiles apart on the same track couple by themselves when placed; this joins cars brought together later or splits a train. Outcome: code COUPLED, UNCOUPLED, NOTHING_TO_COUPLE or NOT_COUPLED, sides, trains (id and car names of the trains it touches after). Also a plan step: {\"action\":\"couple_rolling_stock\", x, y, connect?, side?}.", inputSchema: coupleInput }, async (p, extra) => {
    try { return await step("couple_rolling_stock")(coupleInput.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const requestsInput = z.object(requestsFields).strict().superRefine(issue(requestsIssue));
  tools.registerTool("set_requests", { description: "Set what a requester or buffer chest asks robots for, what a landing pad asks platforms in orbit to drop, or (target {platform}) what a platform hub keeps stocked, with import_from naming the supplying planet; target \"character\" sets your own personal requests (trash names items robots take away; logistic robotics first). merge (default) updates the named items, set replaces the section, remove clears items. A chest or pad needs the body there; a hub is set at once. Only robots and platforms deliver; network: null says no roboport covers the chest.", inputSchema: requestsInput }, async (p, extra) => {
    try {
      const parsed = requestsInput.parse(p);
      // A hub is its platform's window, and the body's own requests need no
      // reach: one RPC, no FIFO.
      if (parsed.target === "character") return await remote("set_requests", parsed, (value) =>
        `your own requests set (${value?.sections?.length ?? 0} sections)`, normalizeRequests);
      if ("platform" in parsed.target) return await remote("set_requests", parsed, (value) =>
        `platform ${value?.target?.platform_name}'s hub requests set (${value?.sections?.length ?? 0} sections)`, normalizeRequests);
      return await step("set_requests")(parsed, extra?.signal);
    } catch (error) { return failure(error); }
  });
  const recipeInput = position.extend({ recipe: z.string(), platform: platformSelector.optional() }).strict();
  tools.registerTool("set_recipe", { description: "Set the recipe of your assembler (or crusher) at a position; with platform, on that space platform without the body, its old contents going to the hub. Furnaces choose their own recipe from their input. An assembler crafts from its input inventory (insert_items puts items there) and holds its products in its output (extract_items takes them).", inputSchema: recipeInput }, async (p, extra) => {
    try {
      const parsed = recipeInput.parse(p);
      if (parsed.platform !== undefined) return await remote("set_recipe", parsed, (value) =>
        `set the ${value?.entity?.name}'s recipe to ${parsed.recipe} on platform ${parsed.platform}`);
      return await step("set_recipe")(parsed, extra?.signal);
    } catch (error) { return failure(error); }
  });
  const createPlatformInput = z.object(createPlatformFields).strict();
  tools.registerTool("create_platform", { description: "Register a new space platform over the body's planet, or over the unlocked planet named in planet, at once. It waits for its starter pack: craft one and send it with launch_rocket. Nothing is built or consumed.", inputSchema: createPlatformInput }, async (p) => {
    try {
      return await remote("create_platform", createPlatformInput.parse(p), (value) =>
        `created platform ${value?.platform?.name} (${value?.platform?.index}) over ${value?.platform?.planet}; it waits for its starter pack`);
    } catch (error) { return failure(error); }
  });
  const launchInput = z.object(launchRocketFields).strict();
  tools.registerTool("launch_rocket", { description: "Load a ready rocket at the silo with cargo (items and counts, or \"requests\": what the platform hub still requests) and launch it to that platform; a platform still waiting for its starter pack needs cargo naming it, e.g. {\"space-platform-starter-pack\": 1}. The body fetches the cargo, walks to the silo and presses launch. It fails at once with the part count when no rocket is ready; partial: true loads what it can get. A rocket lifts 1,000 kg in 20 slots.", inputSchema: launchInput }, async (p, extra) => {
    try { return await step("launch_rocket")(launchInput.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const routeInput = z.object(platformRouteFields).strict().superRefine(issue(routeIssue));
  tools.registerTool("set_platform_route", { description: "Set a space platform's route at once, without the body: stops (locations, each with optional wait conditions in the game's own form, such as {\"type\":\"all_requests_satisfied\"}) replace its schedule; go_to heads for stop n and departs at once; paused holds it still. A stop with no wait conditions is left at once. Locations must be unlocked. Returns the schedule as kept; repeating it changes nothing.", inputSchema: routeInput }, async (p) => {
    try {
      return await remote("set_platform_route", routeInput.parse(p), (value) => {
        const changed = luaArray(value?.changed ?? []);
        return `platform ${value?.platform?.name}'s route: ${changed.length > 0 ? `${changed.join(", ")} set` : "unchanged"}`;
      }, normalizeRoute);
    } catch (error) { return failure(error); }
  });
  const travelInput = z.object(travelFields).strict();
  tools.registerTool("travel", { description: "Go to another surface as a player does: by rocket from a planet up to a platform in orbit (it waits for a ready rocket, and for a platform whose next stop is this planet; via_silo picks the silo), or from aboard down to a planet: it waits aboard until the platform reaches that planet (max_wait_minutes, default 60; NO_ROUTE when the platform's schedule has no stop there, also once the route drops it; PLATFORM_CANNOT_MOVE when the platform stands still with no working thruster). The step holds the FIFO while it waits; only platform-only packages run beside it. plan_status shows its phase, deadline_tick and the platform's state, speed, location and thrusters; LAND_REFUSED carries the platform's facts. Queues one plan and returns; follow it with next_action's next_event. Route the platform first with set_platform_route.", inputSchema: travelInput }, async (p) => {
    try {
      const queued: any = await (await bridge()).call("travel", travelInput.parse(p));
      return result({ ...queued, status: "queued", terminal: false,
        summary: `${queuedPlanSummary(queued)}; travel to ${queued.to ?? JSON.stringify(p.to)}`,
        next_action: nextEventAfter(queued.tick) });
    } catch (error) { return failure(error); }
  });
  tools.registerTool("rotate_entity", { description: "Rotate the entity at a position once, or set its direction 0-15.", inputSchema: position.extend({ direction: z.number().int().min(0).max(15).optional() }).strict() }, async (p, extra) => task("rotate_entity", "rotate", toolPayloads.rotate(p), extra?.signal));
  tools.registerTool("build_plan", { description: "Place up to 25 items in order; each may set a recipe, settings and insert items, or be mirrored. Stops at the first failure by default; earlier placements stay. Without stop_on_error, a step whose approach failed BODY_ON_CONVEYOR or START_COLLISION is retried once after the last.", inputSchema: z.object({ steps: z.array(position.extend({ name: z.string(), direction: z.number().int().optional(), input_target: position.optional(), output_target: position.optional(), belt_to_ground_type: beltToGroundType, recipe: z.string().optional(), insert: items.optional(), mirror: z.boolean().optional(), settings: entitySettings.optional() }).strict()).min(1).max(25), auto_craft: z.boolean().default(true), auto_supply: z.boolean().optional(), stop_on_error: z.boolean().default(true) }).strict() }, async ({ steps, ...rest }, extra) => task("build_plan", "build_plan", toolPayloads.buildPlan(steps, rest), extra?.signal));
  const moveInput = z.object(moveEntityFields).strict();
  tools.registerTool("move_entity", { description: "Move one of your buildings: the body picks it up with its contents, places it at to, and restores its recipe, direction (unless given), settings, fuel, modules and ingredients. A failed placement leaves it in the inventory. Explicit mode robots instead orders native robot deconstruction and blueprint rebuild within a shared covered network; the body must reach the source. Supports empty buildings with modules and native blueprint settings, refuses fluid/content or external-wire loss, waits for verified paid recovery and construction, and reports pending or partial failure. Cancellation retains paid builds; outstanding native requests may continue. Default mode body is unchanged. Item stacks lying at to are taken up (picked_up). Refusals: MOVE_SOURCE_MISSING, MOVE_SOURCE_MISMATCH, MOVE_NOT_PLACEABLE, MOVE_ALREADY_THERE, MOVE_TARGET_BLOCKED; failures: MOVE_SOURCE_GONE, MOVE_MINE_FAILED, MOVE_PLACE_FAILED (cause: the placement's code), MOVE_PLACED_GONE.", inputSchema: moveInput }, async (p, extra) =>
    step("move_entity")(moveInput.parse(p), extra?.signal));
  const exploreInput = z.object(exploreFields).strict();
  tools.registerTool("explore", { description: "Scout on foot toward uncharted land (or a direction 0-15, 0 = north, 4 = east) in legs of up to 64 tiles, charting the chunks within 128 tiles of the body after each, until a charted patch of resource lies within 128 tiles (the chart radius) of the start or a leg's end, or max_distance tiles are walked. Without direction, a patch of resource the force has already charted within max_distance ends it at once without walking (PATCH_FOUND with name, bbox, centroid, distance and charted_before: true); with direction it always scouts that way, and a patch its walk charts ends it (newly_charted: true). EXPLORE_NOT_FOUND names nearest_charted {name, centroid, bbox, distance}, or 'none charted'; charted_unknown: true while the patch list is capped or still filling. A charted patch's distance runs from the body to its bbox (0 inside); a patch seen on the way gives its nearest tile's position and distance.", inputSchema: exploreInput }, async (p, extra) =>
    step("explore")(exploreInput.parse(p), extra?.signal));
  const captureInput = areaSchema(captureFields);
  tools.registerTool("blueprint_capture", { description: "Store your buildings in a charted area (at most 64 x 64 tiles, 100 entities) as a named blueprint of this run. Nothing in the world changes; the same name replaces the old one (names are case-sensitive). An own entity is captured when its footprint touches the area, edge included; poles carry their wires into the blueprint. Returns the blueprint origin: dx/dy are relative to it, so blueprint_place at position = origin rebuilds it where it was captured.", inputSchema: captureInput }, async (p, extra) => {
    try { return await rpc("blueprint_capture", captureInput.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const createInput = z.object({ name: blueprintName, entities: z.array(z.object({ name: z.string().min(1), dx: z.number(), dy: z.number(),
    direction: z.number().int().min(0).max(15).optional(), recipe: z.string().min(1).optional(), mirror: z.boolean().optional(),
    settings: entitySettings.optional() }).strict()).min(1).max(100) }).strict();
  tools.registerTool("blueprint_create", { description: "Store a named blueprint from a layout of entities (name, dx, dy, direction, recipe, mirror, settings) without building anything.", inputSchema: createInput }, async (p) => rpc("blueprint_create", createInput.parse(p)));
  tools.registerTool("blueprint_delete", { description: "Delete a stored blueprint.", inputSchema: named }, async (p) => rpc("blueprint_delete", named.parse(p)));
  const ghostsInput = areaSchema({});
  // The mod's queue-time area check (area_ops.lua validate_area).
  const areaNote = " An area whose right_bottom is not below and right of its left_top fails AREA_INVALID.";
  tools.registerTool("build_ghosts", { description: "Build the ghosts in an area by hand from the inventory, fetching or crafting what is missing; inventory_full (with free_slots) when a fetch found the inventory full." + areaNote, inputSchema: ghostsInput }, async (p, extra) => {
    try { return await step("build_ghosts")(ghostsInput.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const deconstructInput = z.object(deconstructFields).strict().superRefine(issue(deconstructIssue));
  tools.registerTool("deconstruct_area", { description: "Clear an area. mode hand (default): the body mines each of your buildings and the trees and rocks there; robots: mark them for construction robots; cancel: unmark, and remove your entity and tile ghosts there. With platform (robots or cancel) the area is on that space platform and its hub takes the items back. filter limits it to those entity names (a tile name refuses FILTER_NOT_ENTITY; cancel also takes tile names, for tile ghosts). A wagon or locomotive mined by hand comes back as its item with its cargo and fuel in the inventory; when they do not fit it fails INVENTORY_FULL (unload it first), and a fluid wagon still holding fluid is refused." + areaNote, inputSchema: deconstructInput }, async (p, extra) => {
    try { return await step("deconstruct_area")(deconstructInput.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const upgradeInput = areaSchema(upgradeFields);
  tools.registerTool("upgrade_area", { description: "Replace every from entity in an area with to. mode hand (default): the body swaps same-size ones in place, keeping direction and recipe; robots: mark them for upgrade. inventory_full (with free_slots) when a fetch found the inventory full." + areaNote, inputSchema: upgradeInput }, async (p, extra) => {
    try { return await step("upgrade_area")(upgradeInput.parse(p), extra?.signal); }
    catch (error) { return failure(error); }
  });
  const copyInput = z.object(copySettingsFields).strict();
  tools.registerTool("copy_settings", { description: "Copy the recipe, filters and limits of one building onto up to 32 others of the same kind; the body walks within reach of each.", inputSchema: copyInput }, async (p, extra) =>
    step("copy_settings")(copyInput.parse(p), extra?.signal));
  tools.registerTool("queue_plan", { description: `Queue a plan of 1-200 steps and return at once, so the body works while you think. Prefer goal-level steps: get_items, build_layout, blueprint_place. equip and flush_fluid are plan steps only. equip wears armor from the inventory (armor; false takes it off), takes equipment out of its grid (take: {name} or {x, y}) and puts carried equipment in (put: at x, y or where it first fits), in that order, without walking; it returns the grid with movement_bonus and inventory_bonus. A personal roboport in the worn grid, powered by the grid's own generators and batteries, sends the construction robots the body carries to build ghosts and deconstruct marked entities within its area, with items from the body's inventory, while the body does something else. Steps on a space platform (platform set) need no body. Positions are on the body's surface, or after a travel step on its destination; surface names another. A plan for a surface the body leaves is cancelled (SURFACE_LEFT). after_plan_id runs it only after that plan completes. Wait with next_action's next_event: its since_tick still catches a plan that already ended. It returns needs: item totals its steps take (placed and starter items, inserts once per listed target (a query target counts once), craft ingredients less what its craft steps make, tiles, equipment; per item the larger of that and what its get_items steps fetch; not connection, blueprint or area pieces, nor what ghosts or a platform take). Every read's fifo block (factory_status's too) carries queued_demand (needs summed over the plans still queued, the running one from its current step) and short_by (what of it carried items plus stock on the body's surface do not cover), the largest few each: totals only, nothing is reserved or ordered; and upkeep_skipped {tick, items, free_slots} while the latest upkeep pass skipped steps for items the full body could not fetch. hand_craft {total_s, items}: the bill rows its needs would hand-craft from current stock, with hand_craft_s each; absent when none. warnings: steps likely to fall short before they run, each {step, code, item, warning}: TAKE_ONLY_SHORT is a get_items with craft false asking for more than the body carries and chests and machine outputs hold (the rest could only come off a belt, which often fails SUPPLY_SHORTFALL); absent when none. Budget: ${PLAN_BUDGET_RULE}.\n${planContract()}`, inputSchema: queuePlanSchema }, async (input) => {
    try {
      // client_key: the mod answers a call sent again with the same key with
      // the plan the first one queued, so a lost answer is asked for once more.
      const plan = { ...queuePlanSchema.parse(input), client_key: randomUUID() };
      let queued: any;
      try { queued = await (await bridge()).call("queue_plan", plan); }
      catch (error) {
        if (!(error instanceof OutcomeUnknownError)) throw error;
        // Only an answer of the mod settles it; anything else keeps the outcome unknown.
        try { queued = await (await bridge()).call("queue_plan", plan); }
        catch (retryError) { throw retryError instanceof ModError ? retryError : error; }
      }
      return result({ ...queued, status: "queued", terminal: false, summary: queuedPlanSummary(queued),
        next_action: nextEventAfter(queued.tick) });
    } catch (error) { return failure(error); }
  });
  tools.registerTool("run_plan", { description: `Run 1-200 steps and block until the plan is terminal (up to 570 s, then it returns the plan still running: the wait never cancels it, only the plan's own budget ends it); the queue stays empty while you then think, so prefer queue_plan.\n${planContract()}`, inputSchema: runPlanSchema }, async (input, extra) => runPlan(input, extra?.signal));
  const researchInput = z.object({ technology: z.string().min(1).optional(),
    technologies: z.array(z.string().min(1)).max(7).optional(), mode: z.enum(["append", "replace"]).optional() }).strict()
    .refine((p) => (p.technology === undefined) !== (p.technologies === undefined), { message: "give technology or technologies, not both" })
    .refine((p) => p.mode === "replace" ? p.technologies !== undefined : p.technologies?.length !== 0,
      { message: "replace requires technologies (empty clears); append requires a technology or a nonempty list" });
  tools.registerTool("start_research", { description: "Append an unlocked technology (technology), or up to 7 technologies in order (technologies). mode: replace requires an ordered list of up to 7 distinct eligible technologies; [] clears the queue. Validates the full replacement first; prerequisites must be researched or earlier in that list. Native research progress survives suspension and reselection. Returns research_queue and current_research (false when idle). Default mode is append.", inputSchema: researchInput }, async (p) => {
    try { return await rpc("start_research", researchInput.parse(p)); }
    catch (error) { return failure(error); }
  });
  // The pilot's own plans only: the mod refuses a package, upkeep or ended
  // plan (only_source), and logs the origin with the cancel.
  const cancelPlanInput = z.object({ plan_id: z.number().int().positive() }).strict();
  tools.registerTool("cancel_plan", { description: "Cancel one of your own plans (from queue_plan, run_plan or travel), queued or running: its running step stops now; plans chained to it with after_plan_id are cancelled too, and the others behind it move up. Native hand-crafting is retained and reported in the cancelled outcome, including unrelated hand-crafts. A rocket launch or landing already under way still finishes. Packages, upkeep and research are not yours to cancel (NOT_YOUR_PLAN); an ended plan is PLAN_NOT_PENDING.", inputSchema: cancelPlanInput }, async (p) => {
    try {
      const { plan_id } = cancelPlanInput.parse(p);
      const value: any = await (await bridge()).call("cancel", { plan_id, only_source: "pilot", origin: `cancel_plan/${role}` });
      return result({ ...value, plan_id, status: "completed", terminal: true,
        summary: value?.cancelled === 1 ? `plan ${plan_id} cancelled` : `plan ${plan_id}: nothing cancelled`, next_action: null });
    } catch (error) { return failure(error); }
  });
  tools.registerTool("stop", { description: "Emergency stop: cancels the active and queued plans and hand-crafting; upkeep stays off until a plan finishes, unless keep_upkeep is true (retained-work reconciliation). Supervisor only, never for gameplay or routine recovery.", inputSchema: z.object({ keep_upkeep: z.boolean().optional() }).strict() }, async (p) => rpc("cancel", { all: true, origin: `stop/${role}`, ...(p.keep_upkeep === true ? { keep_upkeep: true } : {}) }));
}

type Connection = { rcon: RconClient; bridge: Bridge };
type RconFactory = (opts: RconSettings) => RconClient;
type ConnectionSettings = RconSettings | (() => ConfigDiagnostic);

/** Lazy, singleflight RCON handshake shared by every MCP handler. With
 *  writerRole "pilot" the first connection claims a writer generation, once
 *  per process: every later connection sends the same one with its writes,
 *  so a replacement pilot's claim retires this process. With "supervisor"
 *  the writes are labelled as the supervisor's and nothing is claimed. */
export function createBridgeProvider(
  settings: ConnectionSettings,
  createRcon: RconFactory = (settings) => new RconClient(settings),
  writerRole?: SessionRole,
): () => Promise<Bridge> {
  let connection: Connection | undefined;
  let connecting: Promise<Bridge> | undefined;
  let generation: number | undefined;

  return async () => {
    const diagnostic = typeof settings === "function" ? settings() : undefined;
    if (diagnostic && !diagnostic.ok) throw new Error(diagnostic.error);
    const opts = diagnostic ? diagnostic.config.rcon : settings as RconSettings;
    assertConnectionCompatibility(opts);
    if (!opts.password) throw new Error("setup has not been completed; run `factorio-codex setup`");
    if (connection?.rcon.connected) return connection.bridge;
    if (connecting) return connecting;

    if (connection) {
      const stale = connection;
      connection = undefined;
      stale.rcon.close();
    }

    const attempt = (async () => {
      const rcon = createRcon(opts);
      try {
        await rcon.connect();
        const bridge = new Bridge(rcon);
        await bridge.unlock();
        assertConnectionCompatibility(opts, await bridge.call("ping"), companionVersion());
        if (writerRole === "pilot" && generation === undefined) {
          // The host clock as a floor keeps generations rising across a reloaded save.
          const floor = Math.floor(Date.now() / 1000);
          generation = (await bridge.call<{ generation: number }>("claim_writer", { role: writerRole, floor })).generation;
        }
        bridge.writerGeneration = generation;
        bridge.supervisor = writerRole === "supervisor";
        const owned = { rcon, bridge };
        connection = owned;
        rcon.on("close", () => {
          if (connection === owned) connection = undefined;
        });
        return bridge;
      } catch (error) {
        rcon.close();
        throw error;
      }
    })();
    connecting = attempt;
    attempt.then(
      () => { if (connecting === attempt) connecting = undefined; },
      () => { if (connecting === attempt) connecting = undefined; },
    );
    return attempt;
  };
}

export async function runMcpServer(
  surface: McpSurface = "full",
  configDiagnostic: () => ConfigDiagnostic = diagnoseConfig,
  role: SessionRole = "unknown",
  http = false,
): Promise<void> {
  const instructions = surface === "read-only"
    ? "Read Factorio state without moving, mutating, queueing, cancelling, or controlling the Codex character."
    : "Control one physical Factorio character named Codex. queue_plan returns immediately, while run_plan and single physical tools hold the only physical slot until they finish. Wait with next_event instead of polling. Never use screenshots or screen capture.";
  const pilot = surface === "full" && role === "pilot";
  const writer = surface === "full" && (role === "pilot" || role === "supervisor") ? role : undefined;
  const bridge = createBridgeProvider(configDiagnostic, undefined, writer);
  if (pilot) {
    // The pilot claims its writer generation as it starts (or at its first
    // connection, when the game is not up yet).
    void bridge().catch(() => {});
    // Only the explicitly labelled pilot bridge queues the strategist's packages.
    // Supervisor and unlabelled full-surface sessions may read or stop.
    const packages = createPackageQueue(currentRunDir, bridge);
    setInterval(() => { void packages.tick(); }, 1_000).unref();
  }
  if (http) {
    const ops = new GameOperations();
    registerGameOperations(ops, bridge, configDiagnostic, surface, currentRunDir, role);
    return serveGame(ops);
  }
  const { McpServer } = await import("@modelcontextprotocol/sdk/server/mcp.js");
  const { StdioServerTransport } = await import("@modelcontextprotocol/sdk/server/stdio.js");
  const server = new McpServer({ name: "factorio-codex", version: MCP_SERVER_VERSION }, { instructions });
  registerGameOperations(server as unknown as ToolRegistrar, bridge, configDiagnostic, surface, currentRunDir, role);
  await server.connect(new StdioServerTransport());
}

// The upstream stdio adapter and its contract tests use this name.
export { registerGameOperations as registerMcpTools };
