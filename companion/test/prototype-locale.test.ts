import { fileURLToPath } from "node:url";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { Bridge } from "../src/bridge.js";
import { registerMcpTools } from "../src/mcp/server.js";
import { loadPrototypeLocale, localiseDescribe, localiseSearch } from "../src/prototypeLocale.js";

const dir = fileURLToPath(new URL("./fixtures/prototype-locale", import.meta.url));
const validConfig = () => ({ ok: true, config: { factorioUserDir: "/factorio", rcon: { host: "127.0.0.1", port: 19015, password: "secret" } } } as const);

describe("prototype locale from the game's dump", () => {
  afterEach(() => { delete process.env.FACTORIO_PROTOTYPE_LOCALE_DIR; });

  it("is absent without a directory or any locale file", () => {
    expect(loadPrototypeLocale(undefined)).toBeUndefined();
    expect(loadPrototypeLocale(fileURLToPath(new URL("./fixtures", import.meta.url)))).toBeUndefined();
  });

  it("finds names by every word of their English title", () => {
    const locale = loadPrototypeLocale(dir)!;
    expect(locale.search("lamp")).toEqual(["small-lamp"]);
    expect(locale.search("Gear wheel", "recipe")).toEqual(["iron-gear-wheel"]);
    expect(locale.search("gear lamp")).toEqual([]);
    expect(locale.search("--")).toEqual([]);
  });

  it("titles describe rows by kind, a building by its entity, else its item", () => {
    const locale = loadPrototypeLocale(dir)!;
    const out = localiseDescribe({
      "small-lamp": { kind: "entity", entity: "small-lamp", placed_by_item: "small-lamp" },
      "small-electric-pole": { kind: "entity", entity: "small-electric-pole", placed_by_item: "small-electric-pole" },
      "recipe:iron-gear-wheel": { kind: "recipe", energy: 0.5 },
      gear: { kind: "unknown", did_you_mean: ["iron-gear-wheel"] },
    }, locale) as any;
    expect(out["small-lamp"]).toMatchObject({ title: "Lamp", description: "Lights up the area at night.", kind: "entity" });
    expect(Object.keys(out["small-lamp"]).slice(0, 2)).toEqual(["title", "description"]);
    expect(out["small-electric-pole"].title).toBe("Small electric pole");
    expect(out["recipe:iron-gear-wheel"]).toEqual({ title: "Iron gear wheel", kind: "recipe", energy: 0.5 });
    expect(out.gear).toEqual({ kind: "unknown", did_you_mean: ["iron-gear-wheel"] });
    expect(localiseDescribe({ x: { kind: "item" } }, undefined)).toEqual({ x: { kind: "item" } });
  });

  it("titles search matches by the first kind that has one", () => {
    const locale = loadPrototypeLocale(dir)!;
    const out = localiseSearch({ query: "gear", total: 2, matches: [
      { name: "iron-gear-wheel", types: ["item", "recipe"] }, { name: "no-title", types: ["item"] }] }, locale) as any;
    expect(out.matches).toEqual([{ name: "iron-gear-wheel", title: "Iron gear wheel", types: ["item", "recipe"] },
      { name: "no-title", types: ["item"] }]);
    expect(out.total).toBe(2);
    expect(localiseSearch({ query: "x", total: 0, matches: {} }, undefined)).toEqual({ query: "x", total: 0, matches: [] });
  });

  it("search_prototypes forwards the query and adds the names a title matched", async () => {
    const handlers: Record<string, (args: any) => Promise<any>> = {};
    const schemas: Record<string, any> = {};
    const call = vi.fn(async (method: string, params: any) => method === "describe_prototype"
      ? { "small-lamp": { kind: "entity", entity: "small-lamp" } }
      : { query: params.query, total: 1, matches: [{ name: "small-lamp", types: ["item", "entity"] }] });
    registerMcpTools({ registerTool(name: string, config: any, handler: any) { schemas[name] = config.inputSchema; handlers[name] = handler; } },
      async () => ({ call } as unknown as Bridge), validConfig);
    const parsed = schemas.search_prototypes.parse({ query: "gear" });
    expect(parsed).toEqual({ query: "gear", kind: "any", limit: 20 });
    expect(schemas.search_prototypes.safeParse({ query: "gear", limit: 51 }).success).toBe(false);
    expect(schemas.search_prototypes.safeParse({ query: "gear", kind: "tile" }).success).toBe(false);
    await handlers.search_prototypes(parsed);
    expect(call).toHaveBeenLastCalledWith("search_prototypes", parsed, undefined);
    process.env.FACTORIO_PROTOTYPE_LOCALE_DIR = dir;
    const titled = await handlers.search_prototypes(schemas.search_prototypes.parse({ query: "lamp" }));
    expect(call).toHaveBeenLastCalledWith("search_prototypes", { query: "lamp", kind: "any", limit: 20, include: ["small-lamp"] }, undefined);
    expect(titled.structuredContent.matches[0]).toEqual({ name: "small-lamp", title: "Lamp", types: ["item", "entity"] });
    const described = await handlers.describe_prototype({ names: ["small-lamp"] });
    expect(call).toHaveBeenLastCalledWith("describe_prototype", { names: ["small-lamp"] }, undefined);
    expect(described.structuredContent["small-lamp"]).toEqual({ title: "Lamp", kind: "entity", entity: "small-lamp" });
  });
});
