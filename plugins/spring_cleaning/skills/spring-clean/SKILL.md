---
name: spring-clean
description: Report cleanup candidates for operator review without changing the machine.
---

Run `jeeves --home "{{home}}" plugin run {{plugin_id}} inventory` from the main manager. To check one section, pass `--section processes`, `mcp_servers`, `skills`, `credentials`, or `other`.

Read the coverage and problems before summarizing candidates. Missing evidence is not evidence of absence. Do not print secrets. Inventory does not authorize deletion, process termination, configuration changes, or credential rotation.
