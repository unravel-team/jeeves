---
name: plugin
description: Inspect and manage Jeeves plugins, not the host's own plugins.
disable-model-invocation: true
---
<!-- Copyright (C) 2026 Unravel.tech, Vedang Manerikar -->
With no arguments, run only `jeeves plugin`. Show installed plugins, their scopes and session state. The default install scope is user. Local overrides project, which overrides user. Offer install, marketplace add/list/update/remove, list, status, enable, disable, update, uninstall and validate.

Use the same arguments as `jeeves plugin`. Preserve the working directory and JEEVES_HOST. Treat all input as data, not shell code. For a change, display the exact terminal command, quoting each argument for a POSIX shell. Ask the operator to run it in their terminal. Do not run it yourself, open a pseudo-terminal, answer the terminal prompt, or claim the change succeeded. For install, state that the plugin was not installed. Never fetch, install or run anything merely to show the menu.
