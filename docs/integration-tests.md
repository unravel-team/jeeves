# Executable integration contracts

Run `make test-integration` to build the Zig runner and exercise the CLI. Run `make test` for the integration suite, unit tests, installer tests, and other executable contracts. Neither target needs another checkout.

The runner creates a separate home, state directory, ledger, and tool directory for each scenario. It records commands sent to a fake Rex CLI and fake agents. It checks output, exit status, and changes on disk. Find captures under `.agents/plans/integration-tests/`. After a failure, inspect the retained fixture before rerunning the test.

The scenarios cover intake, task status, manager and deputy startup, worker lifecycle, intercom, event cursors, watchdogs, and maintenance. Package tests feed synthetic activity snapshots to the learning hook and exercise pinned grants through the CLI. Fake terminal responses test launch and recovery decisions without controlling a real session.

## Project reviewer

The `project-reviewer` scenario launches all three hosts through fake Rex. It checks canonical grants, default auto launches in a sibling workspace, explicit read-only arguments, owner conflicts and stop beside an editing worker. Mailbox tests exercise two wake messages and a disposition to a deputy without consuming manager events. These tests do not prove that a provider can use a model or enforce local policy.

For live acceptance, use a throwaway project with zero, one or several reference directories. For each configured host, wait for ready and send two separate packets. Confirm a cited finding against a pinned requirement. Replay the same key, rewrite the range, then change only a reference document. Check the owner's accepted comments and linked fixes. Disconnect and reconnect to test catch-up. Stop the reviewer and confirm the editor remains. Verify that `--read-only` blocks edits. In a separate auto session, check that the reviewer waits for explicit approval before fixing a named finding. Inspect the commits and test results. Do not permit delegation or publication. If a host blocks a required helper, report that host as blocked.

## Agent selection

All roles default to Claude Code with Opus 5.6 (`claude-opus-5-6`) and medium thinking. Managers, deputies, workers, and watchdogs can use `claude`, `agy`, or `pi`. Session learning uses the worker selection. Jeeves starts `agy` with `--mode auto` for edits and safe commands. Review your agent permissions before the first launch.

The tests check arguments and recorded identities. They cannot prove live model access, terminal readiness, or the effect of an operator's permission policy. See [agent selection](../src/assets/instance.md#agent-selection) and [permissions](permissions.md) before live use.
