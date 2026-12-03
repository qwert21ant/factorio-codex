import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { createHash, timingSafeEqual } from "node:crypto";
import { z } from "zod";
import { commands } from "./gameCommands.js";

type Result = { structuredContent: Record<string, unknown>; isError: boolean };
type Operation = { description: string; inputSchema: z.ZodType;
  invoke: (input: unknown, extra: {signal: AbortSignal}) => Promise<Result> };

export class GameOperations {
  readonly entries = new Map<string, Operation>();
  registerTool(name: string, config: unknown, handler: (input: unknown, extra: {signal: AbortSignal}) => Promise<unknown>) {
    const {description, inputSchema} = config as Pick<Operation, "description" | "inputSchema">;
    this.entries.set(name, {description, inputSchema, invoke: async (input, extra) => await handler(input, extra) as Result});
  }
}

export function gameHttp(ops: GameOperations, token: string) {
  if (!token.trim()) throw new Error("Empty game API token");
  const digest = (s: string) => createHash("sha256").update(s).digest();
  const expected = digest("Bearer " + token.trim());
  const routes = new Map(Object.entries(commands).map(([path, name]) =>
    ["/api/v1/" + path.replace(" ", "/"), ops.entries.get(name)]));
  return createServer(async (req, res) => {
    const reply = (status: number, data: unknown) => {
      res.writeHead(status, {"Content-Type":"application/json"}).end(JSON.stringify(data));
    };
    if (req.headers.origin !== undefined) return reply(403, {error:"Browser origin refused"});
    if (!timingSafeEqual(expected, digest(req.headers.authorization ?? ""))) return reply(401, {error:"Bearer token required"});
    const operation = routes.get(req.url ?? "");
    if (!operation) return reply(404, {error:"Unknown game command"});
    if (req.method !== "POST") return reply(405, {error:"POST required"});
    const abort = new AbortController();
    res.once("close", () => { if (!res.writableEnded) abort.abort(); });
    try {
      const chunks: Buffer[] = [];
      let size = 0;
      for await (const chunk of req) {
        size += chunk.length;
        if (size > 4 * 1024 * 1024) return reply(413, {error:"Input exceeds 4 MiB"});
        chunks.push(chunk);
      }
      const input = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      const parsed = operation.inputSchema.safeParse(input);
      if (!parsed.success) return reply(400, {error:parsed.error.issues.slice(0, 3).map(i => i.path.join(".") + " " + i.message).join(", ")});
      const result = await operation.invoke(parsed.data, {signal: abort.signal});
      const data = result.structuredContent;
      const next = data.next_action as {tool?:string; arguments?:unknown} | null;
      const path = next?.tool && Object.keys(commands).find(key => commands[key] === next.tool);
      reply(result.isError ? 422 : 200, path ? {...data, next_action:{command:path, arguments:next?.arguments}} : data);
    } catch (error) {
      if (!res.destroyed) reply(error instanceof SyntaxError ? 400 : 500, {error:error instanceof Error ? error.message : "Game request failed"});
    }
  });
}

export function serveGame(ops: GameOperations) {
  const file = process.env.FACTORIO_API_TOKEN_FILE;
  if (!file) throw new Error("Set FACTORIO_API_TOKEN_FILE");
  gameHttp(ops, readFileSync(file, "utf8")).listen(Number(process.env.FACTORIO_API_PORT ?? 8081),
    process.env.FACTORIO_API_HOST ?? "127.0.0.1");
}
