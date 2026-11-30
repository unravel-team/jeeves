// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
/** Embedded bridge. Only listen talks to the installed pi-intercom broker client.
 * Jeeves owns instance resolution, asset extraction, the exclusive listener lock,
 * and native Zig control-socket clients (list/send/ask/reply).
 */
import { appendFileSync, chmodSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { connect, createServer, type Socket } from "node:net";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const context = JSON.parse(process.env.JEEVES_BRIDGE_CONTEXT!);
const ROOT = context.root;
const PACKAGE = context.package_dir;
const NAME = context.name;
// Managers keep their configured identity; workers keep theirs only for a session.
const SESSION_ID = context.session_id;
const STATE = join(context.state_dir, "intercom");
const CONTROL = join(STATE, "control.sock");
const INBOX = join(STATE, "inbox.jsonl");
const ASKS = join(STATE, "asks.json");

type Request =
  | { op: "list" }
  | { op: "send"; to: string; text: string; expectsReply?: boolean; noWake?: boolean }
  | { op: "reply"; id: string; text: string };
type Response = { ok: true; [key: string]: unknown } | { ok: false; error: string };

const piIntercom = (module: string) => import(pathToFileURL(join(PACKAGE, module)).href);

function emit(event: Record<string, unknown>) {
  const line = JSON.stringify({ at: new Date().toISOString(), ...event });
  // stdout wakes the watching agent; the inbox file survives that agent's restarts.
  appendFileSync(INBOX, line + "\n", { mode: 0o600 });
  process.stdout.write(line + "\n");
}

function loadAsks(): Map<string, string> {
  const map = new Map<string, string>();
  try {
    const raw = JSON.parse(readFileSync(ASKS, "utf8"));
    if (raw && typeof raw === "object" && !Array.isArray(raw)) {
      for (const [k, v] of Object.entries(raw)) {
        if (typeof v === "string" && k.length > 0 && v.length > 0) map.set(k, v);
      }
    }
  } catch {
    // Missing or unreadable asks.json starts fresh without blocking startup.
  }
  return map;
}

function saveAsks(asks: Map<string, string>) {
  const tmp = `${ASKS}.tmp.${process.pid}`;
  writeFileSync(tmp, JSON.stringify(Object.fromEntries(asks), null, 2) + "\n", { mode: 0o600 });
  renameSync(tmp, ASKS);
}

function request(body: Request): Promise<Response> {
  return new Promise((resolvePromise, reject) => {
    const socket = connect(CONTROL);
    let data = "";
    socket.setEncoding("utf8");
    socket.on("connect", () => socket.end(JSON.stringify(body) + "\n"));
    socket.on("data", (chunk) => (data += chunk));
    socket.on("end", () => {
      try {
        resolvePromise(JSON.parse(data));
      } catch {
        reject(new Error(`invalid listener response: ${data.slice(0, 200)}`));
      }
    });
    socket.on("error", (error: NodeJS.ErrnoException) =>
      reject(
        error.code === "ENOENT" || error.code === "ECONNREFUSED"
          ? new Error("the Jeeves intercom listener is not running; start `jeeves intercom listen` first")
          : error,
      ),
    );
  });
}

async function listen(): Promise<never> {
  mkdirSync(STATE, { recursive: true, mode: 0o700 });
  if (await request({ op: "list" }).then(() => true, () => false)) {
    throw new Error(`another listener already owns ${CONTROL}`);
  }
  rmSync(CONTROL, { force: true });

  const { IntercomClient, IntercomSessionHeldError } = await piIntercom("broker/client.ts");
  const { spawnBrokerIfNeeded } = await piIntercom("broker/spawn.ts");
  const { loadConfig } = await piIntercom("config.ts");
  if (typeof IntercomClient !== "function" || typeof IntercomSessionHeldError !== "function" ||
      typeof spawnBrokerIfNeeded !== "function" || typeof loadConfig !== "function") {
    throw new Error("unsupported pi-intercom client API");
  }
  for (const method of ["connect", "disconnect", "send", "listSessions"]) {
    if (typeof IntercomClient.prototype[method] !== "function") throw new Error(`unsupported pi-intercom client: ${method}`);
  }

  // Inbound asks we may answer: message id -> sender session id (persisted across restarts).
  const asks = loadAsks();
  let client: InstanceType<typeof IntercomClient> | null = null;

  const connectOnce = async () => {
    const { brokerCommand, brokerArgs } = loadConfig();
    await spawnBrokerIfNeeded(brokerCommand, brokerArgs);
    const next = new IntercomClient();
    next.on("message", (from: { id: string; name?: string; cwd: string }, message: {
      id: string; replyTo?: string; expectsReply?: boolean; content: { text: string; attachments?: unknown[] };
    }) => {
      if (message.expectsReply) {
        asks.set(message.id, from.id);
        try {
          saveAsks(asks);
        } catch {
          // Keep in-memory routing even if persistence fails.
        }
      }
      emit({
        event: "message", id: message.id, from: from.name ?? from.id, from_id: from.id, cwd: from.cwd,
        ...(message.replyTo ? { reply_to: message.replyTo } : {}),
        expects_reply: Boolean(message.expectsReply), text: message.content.text,
        ...(message.content.attachments?.length ? { attachments: message.content.attachments } : {}),
      });
    });
    next.on("error", () => {});
    const now = Date.now();
    await next.connect(
      { cwd: ROOT, model: "claude-code", pid: context.owner_pid ?? process.pid, startedAt: now, lastActivity: now, name: NAME, status: "idle" },
      SESSION_ID,
    );
    next.once("disconnected", (error: Error) => {
      client = null;
      emit({ event: "disconnected", error: String(error?.message ?? error) });
      void reconnect();
    });
    client = next;
    emit({ event: "connected", session_id: next.sessionId, name: NAME });
  };

  let delay = 1000;
  const reconnect = async (): Promise<void> => {
    for (;;) {
      try {
        await connectOnce();
        delay = 1000;
        return;
      } catch (error) {
        if (error instanceof IntercomSessionHeldError) {
          emit({ event: "fatal", error: `session id "${SESSION_ID}" is held by another live process: ${error.message}` });
          process.exit(1);
        }
        emit({ event: "retrying", error: String((error as Error)?.message ?? error), in_ms: delay });
        await new Promise((r) => setTimeout(r, delay));
        delay = Math.min(delay * 2, 30_000);
      }
    }
  };

  const handle = async (body: Request): Promise<Response> => {
    if (!client) return { ok: false, error: "not connected to the intercom broker (reconnecting)" };
    if (body.op === "list") {
      const sessions = await client.listSessions();
      return {
        ok: true,
        sessions: sessions.map((s: { id: string; name?: string; cwd: string; model: string; status?: string }) => ({
          name: s.name ?? null, id: s.id, cwd: s.cwd, model: s.model, status: s.status ?? null, self: s.id === client?.sessionId,
        })),
      };
    }
    const options = body.op === "reply"
      ? (() => {
          const to = asks.get(body.id);
          return to ? { to, text: body.text, replyTo: body.id } : null;
        })()
      : { to: body.to, text: body.text, ...(body.expectsReply ? { expectsReply: true } : {}), ...(body.noWake ? { noWake: true } : {}) };
    if (!options) return { ok: false, error: `no pending inbound ask with id ${(body as { id: string }).id}` };
    const { to, ...message } = options;
    const result = await client.send(to, message);
    if (!result.delivered) return { ok: false, error: result.reason ?? "delivery failed" };
    if (body.op === "reply") {
      asks.delete(body.id);
      try {
        saveAsks(asks);
      } catch {
        // Delivery succeeded; do not fail reply after the fact.
      }
    }
    return { ok: true, id: result.id, delivery: result.delivery ?? "delivered" };
  };

  const server = createServer({ allowHalfOpen: true }, (socket: Socket) => {
    let data = "";
    socket.setEncoding("utf8");
    socket.on("data", (chunk) => (data += chunk));
    socket.on("end", async () => {
      let response: Response;
      try {
        response = await handle(JSON.parse(data));
      } catch (error) {
        response = { ok: false, error: String((error as Error)?.message ?? error) };
      }
      socket.end(JSON.stringify(response) + "\n");
    });
    socket.on("error", () => {});
  });
  await new Promise<void>((r, reject) => { server.once("error", reject); server.listen(CONTROL, r); });
  chmodSync(CONTROL, 0o600);

  const shutdown = async () => {
    server.close();
    rmSync(CONTROL, { force: true });
    await client?.disconnect().catch(() => {});
    process.exit(0);
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);

  await reconnect();
  return new Promise<never>(() => {});
}

async function main(argv: string[]): Promise<number> {
  if (argv.length === 1 && argv[0] === "listen") return listen();
  throw new Error("usage: jeeves intercom listen");
}

main(process.argv.slice(2)).then(
  (code) => process.exit(code),
  (error) => {
    process.stderr.write(`jeeves intercom: ${(error as Error)?.message ?? error}\n`);
    process.exit(1);
  },
);
