// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Group quotes and backslash escapes. Never perform shell expansion.
function argv(input: string): string[] {
  if (/[\x00-\x1f\x7f-\x9f]/u.test(input)) throw Error("Control character in command");
  const args: string[] = [];
  let word = "", quote = "", escaped = false, started = false;
  for (const ch of input) {
    if (escaped) { word += ch; escaped = false; }
    else if (ch === "\\" && quote !== "'") { escaped = true; }
    else if (quote) { if (ch === quote) quote = ""; else word += ch; }
    else if (ch === "'" || ch === '"') { quote = ch; }
    else if (ch === " ") { if (started) args.push(word); word = ""; started = false; continue; }
    else word += ch;
    started = true;
  }
  if (quote || escaped) throw Error("Unfinished quote or escape");
  if (started) args.push(word);
  return args;
}

export default function management(pi: ExtensionAPI) {
  let skills = "";
  pi.on("session_start", async (_event, ctx) => {
    skills = "";
    if (!process.env.JEEVES_PI_HOME && !process.env.JEEVES_HOME) return;
    const result = await pi.exec("jeeves", ["plugin", "discover-skills"], {cwd: ctx.cwd});
    if (!result.code) skills = result.stdout.trim();
  });
  pi.on("before_agent_start", async (event) => skills ? {systemPrompt: event.systemPrompt + "\n\n" + skills} : undefined);
  pi.registerCommand("jeeves:plugin", {
    description: "Manage Jeeves plugins",
    handler: async (input, ctx) => {
      try {
        const args = argv(input);
        const op = args[0] ?? "list";
        if (!["list", "status", "validate"].includes(op) && !(op === "marketplace" && args[1] === "list")) {
          const quote = (s: string) => "'" + s.replaceAll("'", "'\\''") + "'";
          const command = ["jeeves", "plugin", ...args.map(quote)].join(" ");
          ctx.ui.notify((op === "install" ? "Plugin not installed." : "No change made.") + " Run in your terminal: " + command, "info");
          return;
        }
        const result = await pi.exec("jeeves", ["plugin", ...args], {cwd: ctx.cwd});
        ctx.ui.notify([result.stdout, result.stderr].filter(Boolean).join("\n") || "No plugins listed.", result.code ? "error" : "info");
      } catch (e) { ctx.ui.notify(String(e), "error"); }
    },
  });
}
