import { afterEach, describe, expect, it, vi } from "vitest";
import type { Bridge, TaskClock } from "../src/bridge.js";
import { READ_ONLY_TOOLS, registerMcpTools } from "../src/mcp/server.js";
import { normalizeRailRoute, normalizeTrainHistory, normalizeTrainStatus } from "../src/mcp/toolPayloads.js";
import { entitySettings, layoutIssue, planStepSchema, stepIssue } from "../src/mcp/runPlan.js";
import { eventSummary, waitForEvent, type EventState } from "../src/mcp/events.js";
import { JOB_METHODS, RPC_METHODS } from "../src/protocol/contract.js";
import { commands, definitions } from "../src/gameCommands.js";

const validConfig = () => ({ ok: true, config: { factorioUserDir: "/factorio", rcon: { host: "127.0.0.1", port: 19015, password: "secret" } } } as const);
const READS = ["rail_route", "train_status", "train_history"] as const;

function register(surface: "full" | "read-only", answer: (method: string) => unknown = () => ({})) {
  const handlers: Record<string, (args: any, extra?: any) => Promise<any>> = {};
  const schemas: Record<string, any> = {};
  const descriptions: Record<string, string> = {};
  const call = vi.fn(async (method: string) => answer(method));
  registerMcpTools({ registerTool(name: string, config: any, handler: any) {
    handlers[name] = handler; schemas[name] = config.inputSchema; descriptions[name] = config.description;
  } }, async () => ({ call } as unknown as Bridge), validConfig, surface, undefined, surface === "full" ? "pilot" : "strategist");
  return { handlers, schemas, descriptions, call };
}

describe("rails and trains", () => {
  afterEach(() => vi.restoreAllMocks());

  it("reads rails and trains on both surfaces, writes only on the full one", () => {
    for (const tool of READS) {
      expect(READ_ONLY_TOOLS).toContain(tool);
      expect(RPC_METHODS).toContain(tool);
      expect(JOB_METHODS).not.toContain(tool as never);
    }
    const strategist = register("read-only");
    for (const tool of READS) expect(strategist.handlers[tool]).toBeTypeOf("function");
    expect(strategist.handlers.set_train_schedule).toBeUndefined();
    expect(strategist.handlers.couple_rolling_stock).toBeUndefined();
    const pilot = register("full");
    expect(pilot.handlers.set_train_schedule).toBeTypeOf("function");
    expect(pilot.handlers.couple_rolling_stock).toBeTypeOf("function");
  });

  it("forwards exact read payloads and normalizes empty Lua tables", async () => {
    const { handlers, schemas, call } = register("read-only", (method) => method === "train_status"
      ? { tick: 9, trains: [{ id: 3, cars: [{ name: "cargo-wagon", cargo: [] }], schedule: { current: 1, records: {} } }] }
      : method === "train_history" ? { tick: 9, rows: {}, laps: {} } : { routes: [{ pieces: {}, segments: {} }] });
    const route = { start: { x: 0, y: 1 }, direction: 4, segments: [{ straight: 3 }, { turn: "left" }] };
    await handlers.rail_route!(schemas.rail_route.parse(route));
    expect(call).toHaveBeenLastCalledWith("rail_route", route, undefined);
    expect(schemas.rail_route.safeParse({ start: route.start }).success).toBe(false);
    expect(schemas.rail_route.safeParse({ ...route, routes: [route] }).success).toBe(false);
    expect(schemas.rail_route.safeParse({ routes: [route, route] }).success).toBe(true);
    expect(schemas.rail_route.safeParse({ ...route, segments: [{ turn: "left", straight: 2 }] }).success).toBe(false);
    const status = await handlers.train_status!(schemas.train_status.parse({ at: { x: 1, y: 2 } }));
    expect(call).toHaveBeenLastCalledWith("train_status", { at: { x: 1, y: 2 } }, undefined);
    expect(status.structuredContent.trains[0].cars[0].cargo).toEqual({});
    expect(status.structuredContent.trains[0].schedule.records).toEqual([]);
    expect(schemas.train_status.safeParse({ ids: [1], at: { x: 0, y: 0 } }).success).toBe(false);
    const history = await handlers.train_history!(schemas.train_history.parse({ station: "Ore", limit: 5 }));
    expect(call).toHaveBeenLastCalledWith("train_history", { station: "Ore", limit: 5 }, undefined);
    expect(history.structuredContent).toMatchObject({ rows: [], laps: [] });
    expect(normalizeRailRoute({ routes: [{ pieces: {}, segments: {} }] }).routes[0].pieces).toEqual([]);
    expect(normalizeTrainStatus({ trains: {} }).trains).toEqual([]);
    expect(normalizeTrainHistory({ rows: [{ cargo: [] }], laps: {} }).rows[0].cargo).toEqual({});
  });

  it("sets a schedule and couples cars as one-step plans, also plan steps", async () => {
    const { handlers, schemas, call } = register("full", (method) => method === "queue_plan" ? { plan_id: 7, tick: 1 }
      : method === "plan_status" ? { plan_id: 7, status: "completed", outcomes: [{ step: 1, status: "completed" }] } : {});
    const schedule = { train: 3, records: [{ station: "Ore", wait: [{ type: "full" }, { type: "inactivity", ticks: 300, compare_type: "or" }] },
      { station: "Smelter", wait: [{ type: "empty" }] }],
      interrupts: [{ name: "Refuel", conditions: [{ type: "fuel_item_count_any", condition: { first_signal: { type: "item", name: "coal" }, comparator: "<", constant: 5 } }],
        targets: [{ station: "Fuel", wait: [{ type: "time", ticks: 600 }] }] }], mode: "automatic", go_to: 1 };
    await handlers.set_train_schedule!(schemas.set_train_schedule.parse(schedule));
    expect(call).toHaveBeenCalledWith("queue_plan", expect.objectContaining({ steps: [{ action: "train_schedule", ...schedule }] }));
    expect(schemas.set_train_schedule.safeParse({ train: 3, x: 1, y: 1, mode: "manual" }).success).toBe(false);
    expect(schemas.set_train_schedule.safeParse({ train: 3 }).success).toBe(false);
    expect(schemas.set_train_schedule.safeParse({ train: 3, records: [{ station: "A", wait: [{ type: "all_requests_satisfied" }] }] }).success).toBe(false);
    await handlers.couple_rolling_stock!(schemas.couple_rolling_stock.parse({ x: -171, y: 1, connect: false, side: "front" }));
    expect(call).toHaveBeenCalledWith("queue_plan", expect.objectContaining({ steps: [{ action: "couple_rolling_stock", x: -171, y: 1, connect: false, side: "front" }] }));
    expect(planStepSchema.safeParse({ action: "train_schedule", x: 1, y: 2, mode: "manual" }).success).toBe(true);
    expect(stepIssue({ action: "train_schedule", x: 1, mode: "manual" } as never)).toMatch(/x and y|train/);
    expect(planStepSchema.safeParse({ action: "couple_rolling_stock", x: 1, y: 2 }).success).toBe(true);
    expect(READ_ONLY_TOOLS).not.toContain("set_train_schedule" as never);
  });

  it("takes rail routes in a layout from an anchor and station settings", () => {
    const rails = [{ start: { dx: 0, dy: 1 }, direction: 4, segments: [{ to: { x: 40, y: 1 } }, { turn: "right", degrees: 45 }] }];
    expect(planStepSchema.safeParse({ action: "build_layout", anchor: { x: 0, y: 0 }, entities: [], rails }).success).toBe(true);
    expect(layoutIssue({ anchor: { x: 0, y: 0 }, entities: [], rails })).toBeNull();
    expect(layoutIssue({ site: { near: { x: 0, y: 0 } }, entities: [{}], rails })).toMatch(/anchor/);
    expect(layoutIssue({ anchor: { x: 0, y: 0 }, entities: [] })).toMatch(/rails/);
    expect(entitySettings.parse({ station: { name: "Ore", trains_limit: null, priority: 60 } })).toEqual({ station: { name: "Ore", trains_limit: false, priority: 60 } });
    expect(entitySettings.safeParse({ station: { priority: 300 } }).success).toBe(false);
  });

  it("wakes next_event when a train stops for no path, a full destination or no fuel", async () => {
    let index = 0;
    const samples: EventState[] = [{ tick: 100, queue_depth: 1, fifo_empty: false, human_hold: false },
      { tick: 110, queue_depth: 1, fifo_empty: false, human_hold: false, last_train_event_tick: 105,
        train_events: [{ tick: 105, event: "no_path", train: 21, position: { x: -178, y: 1 }, heading_for: "Unload" }] }];
    const call = vi.fn(async () => samples[Math.min(index++, samples.length - 1)]);
    let now = 0;
    const clock: TaskClock = { now: () => now, async sleep(ms) { now += ms; } };
    const value = await waitForEvent({ call } as unknown as Bridge, { timeout_seconds: 5 },
      { ordersChanged: () => false, packageFailures: () => [] }, undefined, clock);
    expect(value).toMatchObject({ event: "train_stopped", train_events: [{ train: 21, event: "no_path", heading_for: "Unload" }] });
    expect(eventSummary(value)).toMatch(/train 21 no path to Unload at \(-178, 1\)/);
  });

  it("offers the train and rail commands with their search words", () => {
    expect(commands["rail route"]).toBe("rail_route");
    expect(commands["train list"]).toBe("train_status");
    expect(commands["train history"]).toBe("train_history");
    expect(commands["train schedule"]).toBe("set_train_schedule");
    expect(commands["train couple"]).toBe("couple_rolling_stock");
    const help = Object.values(definitions).map(([, text]) => text).join(" ");
    for (const word of ["rail", "train", "locomotive", "wagon", "schedule", "station", "signal"]) expect(help).toContain(word);
  });
});
