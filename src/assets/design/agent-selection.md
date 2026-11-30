# Agent selection design note

Managers require Claude Code. Workers use Pi by default and can select Claude Code.
The built-in defaults are Claude Code `claude-opus-5-5` with `medium` thinking for
managers, deputies and interviews. Workers and session learning use Pi
`openai/gpt-6.2-sol` with `medium` thinking. The watchdog uses the same built-in
worker defaults unless configured.
Read [agent selection](../instance.md#agent-selection) for configuration fields and launch behavior.

## Configuration resolution

`agents.manager`, `agents.deputy`, `agents.worker` and `agents.watchdog` each
accept `program`, `model` and `thinking`.
An omitted model or thinking level uses the built-in default for the selected
program. An explicit empty string omits that argument and leaves the choice to
the agent. Defaults belong to the program: Claude Code defaults to
`claude-opus-5-5` and Pi defaults to `openai/gpt-6.2-sol`.
`agents.deputy` is optional and applies to deputy tabs only. When it is omitted,
deputies use the built-in manager defaults, not the configured main manager
values. The main manager and interviews keep `agents.manager`.
`agents.watchdog` is optional and applies to the watchdog check only. When it is
omitted, the watchdog uses the built-in worker defaults, not the configured
`agents.worker` values. Session learning keeps the worker selection.
If several providers are authenticated, a Pi model needs its provider prefix.

Thinking levels come from the installed help. Claude Code accepts `low`, `medium`,
`high`, `xhigh` and `max` through `--effort`. Pi accepts `off`, `minimal`, `low`,
`medium`, `high`, `xhigh` and `max` through `--thinking`.
An unsupported value fails during configuration resolution, before any command
opens a terminal, and the message lists the accepted values.

## Implementation and authority

The Zig owner is `src/agents.zig`. The terminal adapters launch the selected program with its normal interactive arguments.
Manager startup and interviews use the manager selection. Deputy tabs use the deputy selection. The watchdog check uses the watchdog selection. Session-learning reviews use the worker selection.
No selection adds permission overrides or changes an existing session.
Read [the module map](../../../docs/layout.md) for the launch and worker-messaging owners.

Claude workers receive a derived UUID and private intercom instructions.
Their launch wrapper records the worker name, session ID, and owner PID before execution.
That evidence controls worker messaging lifetime, not task ownership or approval.
Pi workers retain their normal pi-intercom extension.

## Evidence and limits

The agent-selection [integration scenarios](../../../docs/integration-tests.md#agent-selection) exercise launch arguments, models, thinking levels, identities, prompts, and receipts.
They compare executable behavior with fake terminal hosts. They do not prove authentication or policy enforcement in a live agent.
