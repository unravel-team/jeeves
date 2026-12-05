# Write a plugin

## Write a skill without an executable

Create `.claude-plugin/plugin.json` at the repository root:

```json
{"name":"style-guide","version":"1.0.0","description":"Editing guidelines"}
```

Write the guide in `skills/edit/SKILL.md`. Put supporting files beside it, for example in `skills/edit/references/`. Run `jeeves plugin validate .` to inspect the package. From a GitHub repository, an operator can install the snapshot with `jeeves plugin install OWNER/REPO` and read it with `jeeves skill show style-guide/edit`. There is no release archive, sidecar, or setup script to maintain.

To offer several packages, publish a [marketplace catalog](plugins.md#use-a-marketplace). A host session uses the same CLI selection as the terminal: local, then project, then user. After installation, restart the host and check `jeeves plugin discover-skills`. Do not put a worker brief under `skills/`. Keep it under `prompts/` and declare it only in the Jeeves sidecar.

## Write an executable package

This example builds `hello`, a shell plugin with a manual command and an idle watcher hook. It needs no server, agent, or Jeeves home.

## Create the package

Run `mkdir -p pkg/bin pkg/.claude-plugin pkg/.jeeves-plugin`. Save this portable manifest as `pkg/.claude-plugin/plugin.json`:

```json
{"name":"hello","version":"1.0.0","description":"Print a greeting"}
```

Save the executable declarations as `pkg/.jeeves-plugin/plugin.json`:

```json
{
  "api": 2,
  "entry": "bin/hello",
  "commands": [{"name":"greet","home":"optional","role":"any","mode":"command"}],
  "hooks": [{"name":"watch.tick","effects":[]}],
  "prerequisites": []
}
```

Save this script as `pkg/bin/hello`. Make it executable with `chmod +x pkg/bin/hello`.

```sh
#!/bin/sh
case "$1" in
  greet) printf 'Hello from %s\n' "$JEEVES_PLUGIN_ID" ;;
  hook) [ "$2" = watch.tick ] || exit 2
        cat >/dev/null
        printf '%s\n' '{"api":1,"status":"idle"}' ;;
  *) exit 2 ;;
esac
```

## Edit and run

```sh
jeeves plugin link ./pkg
jeeves plugin run hello greet
```

Expect `Hello from hello`. Edit the greeting and run the command again. A link reads your working files. You do not need to reinstall after each edit. Jeeves does not run watcher hooks from a link.

| Environment variable | Value |
|---|---|
| `HOME`, `PATH` | Login home and the operator's absolute search directories |
| `USER`, `LOGNAME`, `TMPDIR`, `LANG`, `LC_*`, `TERM`, `TZ` | Values from the operator's environment |
| `JEEVES_BIN` | Absolute path to Jeeves |
| `JEEVES_PLUGIN_API`, `JEEVES_PLUGIN_ID`, `JEEVES_PLUGIN_ROOT` | API number (`1`), package ID, and package directory |
| `JEEVES_HOME`, `JEEVES_REPO_ROOT` | Selected home and optional repository root |
| `JEEVES_PLUGIN_CONFIG` | Path to the selected home's plugin configuration file. The file can be absent. |
| `JEEVES_PLUGIN_STATE`, `JEEVES_PLUGIN_LOG` | Private state and log directories for this plugin and home |
| `JEEVES_PLUGIN_RECEIPTS` | Tick only: directory of receipt snapshots for prior requests |

Without a selected home, Jeeves omits the home, repository, configuration, state, and log variables. A plugin runs as your login user, not in a sandbox.

## Test the hook offline

Feed a synthetic observation to the same entry that Jeeves calls. This idle hook consumes the input but needs no files or credentials:

```sh
pkg/bin/hello hook watch.tick <<'JSON'
{"api":1,"id":"hello","hook":"watch.tick","invocation_id":"00000000000000000000000000000001","home":"/example/home","observed_at":"2026-01-01T00:00:00Z"}
JSON
```

Expect exactly `{"api":1,"status":"idle"}` on stdout. Send diagnostic messages to stderr. See the [plugin contract](plugins.md) for hooks that request a worker.

## Package and publish

Ship a static binary for the target platform or a script that uses system tools. Use ASCII path names and regular files and directories only. API 1 rejects symbolic links, hard links, and archives with more than 4,096 entries. The size limits are 64 MiB compressed and 128 MiB expanded.

```sh
tar -czf hello-1.0.0-any.tar.gz -C pkg .
shasum -a 256 hello-1.0.0-any.tar.gz > SHA256SUMS
```

The `-C pkg .` puts the manifest at the archive root. For a native binary, use `<id>-<version>-<platform>.tar.gz`, such as `hello-1.0.0-darwin_arm64.tar.gz`. For a portable script, use `-any.tar.gz`. If you ship both, include both names in the checksum command. Each checksum line contains the SHA-256 digest, two spaces, the exact filename, and a newline.

Run `jeeves plugin remove hello` to remove the link. To test the archive, run `jeeves plugin install ./hello-1.0.0-any.tar.gz`, then `jeeves plugin run hello greet`. Publish the archive and `SHA256SUMS` on a GitHub release tagged `hello-v1.0.0`. Readers can install it with `jeeves plugin install OWNER/REPO@hello-v1.0.0`.
