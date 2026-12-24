# Agent selection design note

All roles default to Claude Code with Opus 5.6 (`claude-opus-5-6`) and medium thinking. Every role can use `claude`, `agy`, or `pi`. Session learning uses the worker selection. Jeeves starts `agy` with `--mode auto` for edits and safe commands. Review your agent permissions before the first launch.
Read [agent selection](../instance.md#agent-selection) for configuration fields and launch behavior.

## Configuration resolution

`agents.manager`, `agents.deputy`, `agents.worker`, `agents.reviewer` and `agents.watchdog` each
accept `program`, `model` and `thinking`.
An omitted model or thinking level uses the built-in default for the selected
program. An explicit empty string omits that argument and leaves the choice to
the agent. Defaults belong to the program: Claude Code defaults to
`claude-opus-5-6`, Antigravity defaults to `gemini-4-neon` with high effort, and Pi defaults to `openai/gpt-6.2-sol`.
`agents.deputy` is optional and applies to deputy tabs only. When it is omitted,
deputies inherit the manager selection. The main manager and interviews keep `agents.manager`.
The project reviewer defaults to Claude independently of the worker, manager and deputy.
`agents.watchdog` is optional and applies to the watchdog check only. When it is
omitted, the watchdog inherits the worker selection. Session learning keeps the worker selection.
If several providers are authenticated, a Pi model needs its provider prefix.

Thinking levels come from the installed help. Claude Code accepts `low`, `medium`,
`high`, `xhigh` and `max` through `--effort`. Pi accepts `off`, `minimal`, `low`,
`medium`, `high`, `xhigh` and `max` through `--thinking`.
An unsupported value fails during configuration resolution, before any command
opens a terminal, and the message lists the accepted values.

## Implementation and authority

The Zig owner is `src/agents.zig`. The terminal adapters launch the selected program with its normal interactive arguments.
Manager startup and interviews use the manager selection. Deputy tabs use the deputy selection. The watchdog check uses the watchdog selection. Session-learning reviews use the worker selection.
The operator owns the effective policy. Selecting a program does not change an existing session.
Read [the module map](../../../docs/layout.md) for the launch and worker-messaging owners.

Claude workers receive a derived UUID and private intercom instructions.
Their launch wrapper records the worker name, session ID, and owner PID before execution.
That evidence controls worker messaging lifetime, not task ownership or approval.
Pi workers use the same identity wrapper. Jeeves passes a verified installed extension to Pi or writes the bundled copy to private runtime state. Only the selected extension path activates the tools. A Pi manager or deputy starts its watcher and event reader on session start. An interview starts neither helper.

## Evidence and limits

The agent-selection [integration scenarios](../../../docs/integration-tests.md#agent-selection) exercise launch arguments, models, thinking levels, identities, prompts, and receipts.
They compare executable behavior with a fake Rex CLI. They do not prove authentication or policy enforcement in a live agent.
