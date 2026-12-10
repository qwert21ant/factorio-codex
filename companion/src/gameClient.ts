import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { request as httpRequest } from "node:http";
import { request as httpsRequest } from "node:https";
import { z } from "zod";
import { commands, definitions, groups } from "./gameCommands.js";
import { GameOperations } from "./gameApi.js";
import { registerGameOperations } from "./mcp/server.js";
import { diagnoseConfig } from "./config.js";
import { schemaView, toolError } from "./gameCliOutput.js";
import { directionsToNumbers, parseDirectionFlag, withDirectionNames } from "./cliDirections.js";

type Data = Record<string, unknown>;
type Field = {type?: string; enum?: string[]; default?: unknown; items?: Field; anyOf?: Field[]; oneOf?: Field[]; maxItems?: number; minimum?: number; maximum?: number};
const configDir = join(homedir(), ".config", "factorio-cli");
export const gameHelp = "Game commands: " + groups.join(", ") + "\nRun factorio-codex <group> --help or <group> <command> --help.";
const positionals: Record<string, string> = {"plan wait":"plan_id", "plan status":"plan_id", "plan cancel":"plan_id",
  "belt result":"measurement_id", "research start":"technology", "catalog search":"query", "catalog describe":"names"};
// Positional words of these commands make one phrase: catalog search electronic circuit.
const phrases = new Set(["catalog search"]);

async function post(path: string, args: Data): Promise<{ok:boolean; data:Data}> {
  const file = join(configDir, "url");
  const base = process.env.FACTORIO_API_URL ?? (existsSync(file) ? readFileSync(file, "utf8").trim() : "http://127.0.0.1:8081/api/v1");
  const url = new URL(base.replace(/\/$/, "") + "/" + path.replace(" ", "/"));
  const token = readFileSync(process.env.FACTORIO_API_TOKEN_FILE ?? join(configDir, "token"), "utf8").trim();
  if (!token) throw new Error("Empty game API token");
  if (url.protocol !== "http:" && url.protocol !== "https:") throw new Error("Expected an HTTP game API URL");
  return new Promise((resolve, reject) => {
    const req = (url.protocol === "https:" ? httpsRequest : httpRequest)(url, {method:"POST",
      headers:{authorization:"Bearer " + token, "content-type":"application/json"}}, res => {
      const chunks: Buffer[] = [];
      res.on("data", chunk => chunks.push(chunk));
      res.on("error", reject);
      res.on("end", () => {
        try {
          const data = JSON.parse(Buffer.concat(chunks).toString("utf8"));
          resolve({ok:res.statusCode === 200, data});
        } catch { reject(new Error("Invalid game API response (HTTP " + res.statusCode + ")")); }
      });
    });
    req.on("error", reject);
    req.end(JSON.stringify(args));
  });
}

function parseValue(value: string, spec: Field): unknown {
  if (spec.type === "string") return value;
  if (spec.type === "array" && spec.items?.type === "string" && !value.startsWith("[")) return value.split(",");
  try { return JSON.parse(value); } catch {
    if ((spec.anyOf ?? spec.oneOf)?.some(choice => choice.type === "string")) return value;
    throw new Error("Expected " + (spec.type ?? "JSON") + " value");
  }
}

/** A map_render result as text: its lines, then one legend row per glyph. */
export function mapText(data: Data): string {
  const lines = Array.isArray(data.lines) ? data.lines.map(String) : [];
  const legend = data.legend && typeof data.legend === "object" ? Object.entries(data.legend as Data) : [];
  legend.sort(([a], [b]) => a.localeCompare(b));
  const rows = legend.map(([glyph, meaning]) => `  ${glyph.padEnd(4)} ${String(meaning)}`);
  const extra = [data.omitted_machines ? `(${data.omitted_machines} more machines not listed)` : "",
    data.hidden ? `(${data.hidden} entities reaching in from uncharted chunks not drawn)` : ""].filter(Boolean);
  // The resource and terrain layers' totals; exact amounts stay in the JSON.
  const resources = Array.isArray(data.resources) ? data.resources.map((row: any) =>
    `  ${String(row.glyph ?? "?").padEnd(4)} ${row.name}: ${row.tiles} tiles, ${row.amount} in all` +
    (row.covered ? `, ${row.covered} tiles under buildings` : "")) : [];
  const terrain = data.terrain as any;
  const ground = terrain && typeof terrain === "object" ? [`  liquid ${terrain.liquid?.tiles ?? 0} tiles` +
    (terrain.liquid?.covered ? ` (${terrain.liquid.covered} under buildings)` : "") +
    `, cliffs ${terrain.cliffs?.count ?? 0}, trees ${terrain.trees ?? 0}, rocks ${terrain.rocks ?? 0}`] : [];
  return [...lines, "", "Legend:", ...rows, ...extra,
    ...(resources.length ? ["", "Resources (exact amounts per tile in the JSON):", ...resources] : []),
    ...(ground.length ? ["", "Terrain:", ...ground] : [])].join("\n");
}

export async function gameClient(argv: string[]) {
  const [group, verb, ...raw] = argv;
  const flags = raw.flatMap(arg => {
    const equals = arg.startsWith("--") ? arg.indexOf("=") : -1;
    return equals < 0 ? [arg] : [arg.slice(0, equals), arg.slice(equals + 1)];
  });
  const ops = new GameOperations();
  registerGameOperations(ops, async () => { throw new Error("Offline command catalog"); }, diagnoseConfig, "full", undefined, "pilot");
  const members = Object.keys(commands).filter(key => key.startsWith(group + " "));
  if (group === "plan") members.push("plan wait");
  const describe = (key: string) => key === "plan wait" ? "Wait for a submitted plan to end and print the same answer as plan status (outcomes included); exit code 2 unless it completed."
    : definitions[key]![1];
  if (!verb || verb === "--help" || verb === "-h") {
    console.log(members.map(key => key + "  " + describe(key)).join("\n"));
    return;
  }
  const key = group + " " + verb;
  const wait = key === "plan wait";
  const path = wait ? "plan status" : key;
  const op = ops.entries.get(commands[path]!);
  if (!op) throw new Error("Unknown command " + key + ". See " + group + " --help");
  const schema = z.toJSONSchema(op.inputSchema, {io:"input", unrepresentable:"any"});
  const props = schema.properties as Record<string, Field>;
  const positional = positionals[key];
  const filePlan = key === "plan submit" || key === "plan run";
  // map render --text prints the grid and its legend as plain text.
  const textMap = key === "map render";
  if (flags.includes("--help") || flags.includes("-h")) {
    const many = positional && (props[positional]?.type === "array" || phrases.has(key)) ? "..." : "";
    console.log("Usage: factorio-codex " + key + (positional ? " [" + positional + many + "]" : filePlan ? " [FILE|-]" : "") + " [options]\n" + (flags.includes("--full") && !wait ? op.description : describe(key)));
    for (const [name, field] of Object.entries(props)) {
      if (wait && name !== "plan_id") continue;
      const hint = name === "direction" && !field.enum ? "0-15|N|NE|E|SE|S|SW|W|NW|NNE|..."
        : name === "directions" ? "0-15|N|NE|E|...[]" : field.enum?.join("|") ?? (field.type === "array" ? (field.items?.type ?? "JSON") + "[]" : field.type ?? field.anyOf?.map(choice => choice.type).join("|") ?? "JSON");
      const limits = name === "direction" ? "" : [field.maxItems !== undefined ? "at most " + field.maxItems : "",
        field.minimum !== undefined && field.maximum !== undefined ? field.minimum + "-" + field.maximum : ""].filter(Boolean).join(", ");
      console.log("  --" + name.replaceAll("_","-") + " <" + hint + ">" + (limits ? " (" + limits + ")" : "") + (schema.required?.includes(name) ? " (required)" : ""));
    }
    if (textMap) console.log("  --text          Print the map and its legend as plain text");
    console.log("  --input FILE|-|JSON  Read the argument object from a file, stdin or '{...}'\n" +
      "  A list option takes a,b or repeats (--names a --names b); an object option takes JSON '{...}'\n" +
      "  --schema        Print input schema" +
      (props.steps ? " (use --step ACTION for one step)" : "") + "\n  --full          Show complete schema or error details");
    return;
  }
  const full = flags.includes("--full");
  if (flags.includes("--schema")) {
    const i = flags.indexOf("--step");
    if (i >= 0 && !flags[i+1]) throw new Error("--step needs an action");
    console.log(JSON.stringify(schemaView(schema, i >= 0 ? flags[i+1] : undefined, full)));
    return;
  }
  const args: Data = Object.create(null);
  // A list given twice on the command line adds up; an input object sets each name once.
  function put(name: string, value: unknown, adds = false) {
    if (!Object.hasOwn(props, name) || (wait && name !== "plan_id")) throw new Error("Unknown argument: " + name);
    if (Object.hasOwn(args, name)) {
      const before = args[name];
      if (adds && Array.isArray(before) && Array.isArray(value)) { args[name] = [...before, ...value]; return; }
      throw new Error("Duplicate argument: " + name);
    }
    args[name] = value;
  }
  let text = textMap && flags.includes("--text");
  function load(file: string) {
    const source = file.trimStart().startsWith("{") ? file : readFileSync(file === "-" ? 0 : file, "utf8");
    const obj: unknown = JSON.parse(source);
    if (!obj || typeof obj !== "object" || Array.isArray(obj)) throw new Error("Expected an argument object");
    for (const [k,v] of Object.entries(obj)) {
      if (textMap && k === "text") { text = v === true; continue; }
      put(k,v);
    }
  }
  for (let i=0; i<flags.length; i++) {
    const flag = flags[i]!;
    if (flag === "--full" || (textMap && flag === "--text")) continue;
    if (flag === "--input" || (filePlan && !flag.startsWith("--"))) {
      const file = flag === "--input" ? flags[++i] : flag;
      if (!file) throw new Error("--input needs FILE or -");
      load(file);
      continue;
    }
    if (!flag.startsWith("--") && positional) {
      if (phrases.has(key) && typeof args[positional] === "string") args[positional] += " " + flag;
      else put(positional, parseValue(flag, props[positional]!), true);
      continue;
    }
    const name = flag.slice(2).replaceAll("-", "_");
    if (!flag.startsWith("--") || !Object.hasOwn(props, name)) throw new Error("Unknown option " + flag + ". See " + key + " --help");
    let value = flags[i+1];
    if (props[name]?.type === "boolean" && (value === undefined || value.startsWith("--"))) value = "true";
    else { i++; if (value === undefined || value.startsWith("--")) throw new Error(flag + " needs a value"); }
    put(name, parseDirectionFlag(name, value) ?? parseValue(value, props[name]!), true);
  }
  if (wait) Object.assign(args, {wait_until:"terminal",timeout_seconds:25});
  // Compass names (N, NE, E, ..., NNE) become defines.direction numbers.
  Object.assign(args, directionsToNumbers({...args}));
  const valid = op.inputSchema.safeParse(args);
  if (!valid.success) throw new Error(valid.error.issues.slice(0,3).map(i => i.path.join(".") + " " + i.message).join(", "));
  for (;;) {
    const {ok, data} = await post(path, args);
    if (wait && data.plan_id === args.plan_id && data.terminal === true) {
      // The same answer plan status gives, wherever the output goes.
      console.log(JSON.stringify(withDirectionNames(data)));
      if (data.status !== "completed") process.exitCode = 2;
      return;
    }
    if (!ok) { console.error(JSON.stringify(full ? data : toolError(data))); process.exitCode = 1; return; }
    if (!wait) { console.log(text ? mapText(data) : JSON.stringify(withDirectionNames(data))); return; }
    if (data.plan_id !== args.plan_id || !["queued","running","waiting"].includes(String(data.status))) throw new Error("Unexpected plan response");
  }
}
