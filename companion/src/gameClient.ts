import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";

function argumentsFrom(source: string | undefined): Record<string, unknown> {
  if (!source && process.stdin.isTTY) return {};
  const raw = readFileSync(!source || source === "-" ? 0 : source, "utf8");
  const parsed: unknown = !source && !raw.trim() ? {} : JSON.parse(raw);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("Expected a JSON object with tool arguments");
  }
  return parsed as Record<string, unknown>;
}

export async function gameClient(args: string[]) {
  const [command, action, input] = args;
  const wait = command === "plan" && action === "wait";
  if (!action || args.length > 3 || (command === "plan" && !wait && action !== "submit")) {
    throw new Error("Usage: call <tool> [file|-] or plan submit [file|-] or plan wait <id>");
  }
  const id = Number(input);
  if (wait && (!Number.isSafeInteger(id) || id < 1)) throw new Error("Expected positive plan ID");
  const params = wait ? {} : argumentsFrom(input);
  const config = join(homedir(), ".config", "factorio-mcp");
  const urlFile = join(config, "url");
  const url = new URL(process.env.FACTORIO_MCP_URL ?? (existsSync(urlFile)
    ? readFileSync(urlFile, "utf8").trim() : "http://127.0.0.1:8081/mcp"));
  const tokenPath = process.env.FACTORIO_MCP_TOKEN_FILE ?? join(config, "token");
  const token = readFileSync(tokenPath, "utf8").trim();
  if (!token) throw new Error("Empty bearer token file");
  const client = new Client({ name: "factorio-codex-cli", version: "1" });
  try {
    await client.connect(new StreamableHTTPClientTransport(url, {
      requestInit: { headers: { authorization: "Bearer " + token }, redirect: "error" },
    }));
    async function call(name: string, parameters: Record<string, unknown>) {
      const result = await client.callTool({ name, arguments: parameters });
      const structured = result.structuredContent;
      const data: Record<string, unknown> = structured && typeof structured === "object" && !Array.isArray(structured)
        ? structured as Record<string, unknown> : { content: result.content };
      // The pilot flags failed and cancelled plans as MCP errors but still
      // returns a valid terminal plan record with per-step outcomes.
      if (result.isError && !(wait && data.plan_id === id && data.terminal === true)) {
        throw new Error(JSON.stringify(data));
      }
      return data;
    }
    if (!wait) {
      console.log(JSON.stringify(await call(command === "plan" ? "queue_plan" : action, params)));
      return;
    }
    for (;;) {
      const p = await call("plan_status", { plan_id: id, wait_until: "terminal", timeout_seconds: 25 });
      if (p.plan_id !== id) throw new Error("Unexpected plan_status response: " + JSON.stringify(p));
      if (["queued", "running", "waiting"].includes(String(p.status))) continue;
      if (!["completed", "partial", "failed", "cancelled"].includes(String(p.status))) {
        throw new Error("Unknown plan status: " + JSON.stringify(p));
      }
      const failure = Array.isArray(p.outcomes) && p.outcomes.find(row => row.status !== "completed");
      console.log(JSON.stringify({ plan_id: id, status: p.status, completed_steps: p.completed_steps,
        total_steps: p.total_steps, first_failure: failure || null, summary: p.summary }));
      if (p.status !== "completed") process.exitCode = 2;
      return;
    }
  } finally {
    await client.close();
  }
}
