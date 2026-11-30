/** Embedded bridge. Only listen talks to the installed pi-intercom broker client.
 * Go owns instance resolution, asset extraction and the exclusive listener lock.
 * Other commands use the listener's local control socket, preserving one identity.
 */
import { appendFileSync, chmodSync, mkdirSync, rmSync } from "node:fs";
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

  // Inbound asks we may answer: message id -> sender session id.
  const asks = new Map<string, string>();
  let client: InstanceType<typeof IntercomClient> | null = null;

  const connectOnce = async () => {
    const { brokerCommand, brokerArgs } = loadConfig();
    await spawnBrokerIfNeeded(brokerCommand, brokerArgs);
    const next = new IntercomClient();
    next.on("message", (from: { id: string; name?: string; cwd: string }, message: {
      id: string; replyTo?: string; expectsReply?: boolean; content: { text: string; attachments?: unknown[] };
    }) => {
      if (message.expectsReply) asks.set(message.id, from.id);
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
    if (body.op === "reply") asks.delete(body.id);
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

function parse(argv: string[]) {
  const [command, ...rest] = argv;
  const flags: Record<string, string | boolean> = {};
  for (let i = 0; i < rest.length; i++) {
    const key = rest[i];
    if (!key.startsWith("--")) throw new Error(`unexpected argument: ${key}`);
    if (key === "--no-wake") flags.noWake = true;
    else if (i + 1 < rest.length) flags[key.slice(2)] = rest[++i];
    else throw new Error(`${key} needs a value`);
  }
  const allowed: Record<string, string[]> = {
    listen: [], list: [], send: ["to", "text", "noWake"], ask: ["to", "text", "noWake"], reply: ["id", "text"],
  };
  if (!allowed[command]) throw new Error("usage: jeeves intercom <listen|list|send|ask|reply>");
  for (const key of Object.keys(flags)) if (!allowed[command].includes(key)) throw new Error(`unexpected flag: ${key}`);
  return { command, flags };
}

async function text(value: string | boolean | undefined): Promise<string> {
  if (typeof value !== "string" || value.length === 0) throw new Error("--text is required (use - to read stdin)");
  if (value !== "-") return value;
  let input = "";
  for await (const chunk of process.stdin) input += chunk;
  return input.trimEnd();
}

async function main(argv: string[]): Promise<number> {
  const { command, flags } = parse(argv);
  const required = (key: string) => {
    if (typeof flags[key] !== "string") throw new Error(`--${key} is required`);
    return flags[key] as string;
  };
  let response: Response;
  switch (command) {
    case "listen":
      return listen();
    case "list":
      response = await request({ op: "list" });
      break;
    case "send":
    case "ask":
      response = await request({
        op: "send", to: required("to"), text: await text(flags.text),
        ...(command === "ask" ? { expectsReply: true } : {}), ...(flags.noWake ? { noWake: true } : {}),
      });
      break;
    case "reply":
      response = await request({ op: "reply", id: required("id"), text: await text(flags.text) });
      break;
    default:
      throw new Error("usage: jeeves intercom <listen|list|send|ask|reply> [--to <session>] [--id <message-id>] [--text <text|->] [--no-wake]");
  }
  process.stdout.write(JSON.stringify(response) + "\n");
  return response.ok ? 0 : 1;
}

main(process.argv.slice(2)).then(
  (code) => process.exit(code),
  (error) => {
    process.stderr.write(`jeeves intercom: ${(error as Error)?.message ?? error}\n`);
    process.exit(1);
  },
);
