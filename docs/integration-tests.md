# Executable integration contracts

Run `make test-integration` to build the Zig runner and exercise the CLI. Run `make test` for the integration suite, unit tests, installer tests, and other executable contracts. Neither target needs another checkout.

The runner creates a separate home, state directory, ledger, and tool directory for each scenario. It records commands sent to fake terminal hosts and agents. It checks output, exit status, and changes on disk. Find captures under `.agents/plans/integration-tests/`. After a failure, inspect the retained fixture before rerunning the test.

The scenarios cover intake, task status, manager and deputy startup, worker lifecycle, intercom, event cursors, watchdogs, and maintenance. Package tests feed synthetic activity snapshots to the learning hook and exercise pinned grants through the CLI. Fake terminal responses test launch and recovery decisions without controlling a real session.

## Agent selection

All roles default to Claude Code with Opus 5.5 and medium thinking. Managers, deputies, and interviews can also use Antigravity CLI (`agy`). Workers and watchdogs can use `claude`, `agy`, or `pi`. Session learning uses the worker selection. Jeeves starts `agy` with `--mode auto` for edits and safe commands. Review your agent permissions before the first launch.

The tests check arguments and recorded identities. They cannot prove live model access, terminal readiness, or the effect of an operator's permission policy. See [agent selection](../src/assets/instance.md#agent-selection) and [permissions](permissions.md) before live use.
