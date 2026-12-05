# Install Jeeves

## Install a release

Use an Apple Silicon Mac. The [README install command](../README.md#install) downloads the installer to a temporary file. For a private repository, it needs GitHub CLI with read access to `unravel-team/jeeves`. For public access, it can use `curl` without a login.

The installer selects the highest published core version (`vN.N.N`) once. It tries public HTTPS first, then `gh api` for private access. It downloads the `darwin_arm64` archive and `SHA256SUMS` from the same release. It uses `sha256sum` or `shasum` to check the archive before replacing any executable. This check detects a damaged download. It is not an independent signature from the publisher.

By default, only `jeeves` goes in `~/.local/bin`. To choose another directory, set `BINDIR` in the installer environment. Installation needs no sudo or Zig. It does not create a Jeeves home, install skills, or start agents.

If a private download fails, run `gh auth status --hostname github.com`. Make sure that your account can read the repository and that the release has an archive and `SHA256SUMS`.

## Inspect and install a specific release

In a scratch directory, set `tag` to a published release. For example, in sh, Bash, or zsh:

```sh
tag=v2.0.42
```

For private access, download the script with your GitHub login:

```sh
gh api -H 'Accept: application/vnd.github.raw+json' \
  "repos/unravel-team/jeeves/contents/install.sh?ref=$tag" > install-jeeves.sh
```

For public access, use HTTPS instead:

```sh
curl --disable --proto '=https' --proto-redir '=https' -fsSL \
  "https://raw.githubusercontent.com/unravel-team/jeeves/$tag/install.sh" -o install-jeeves.sh
```

If the download fails, stop. After a successful download, read `install-jeeves.sh`. If you approve the script, run it with the same tag:

```sh
sh install-jeeves.sh "$tag"
```

## Build from source

Use a full checkout on Apple Silicon macOS. The build uses the complete commit history for its version. Install Zig 0.17.0 and the [development tools](development.md#build-and-run) first. From the root of the checkout, run:

```sh
make install
```

This runs checks and tests before it builds and installs `jeeves`. To select another directory, use `make install BINDIR="$HOME/tools/bin"` instead.

## After installation

Run `jeeves --version`, then follow the [quick start](../README.md#quick-start). For later releases, see [Update](../README.md#update). Updating `jeeves` does not change your home or restart a running manager.

`jeeves update` installs beside the running executable. Use `jeeves update --json` for machine-readable output. The `release_notes` field contains the notes or `null`. To disable the daily background check for update notices, set `JEEVES_NO_UPDATE_CHECK=1`.

## Upgrade from 2.0

1. While still on 2.0, stop the main watcher for each home. Stop the managed session with `jeeves --home HOME stop`. Stop any separately started watcher too.
2. Reconcile outstanding plugin jobs with their Beads and worker receipts. Finish active reviews or resolve uncertain launches from evidence. Preserve private cursors and pinned job trees.
3. Record the installed packages. Remove the old selection with the 2.0 command `jeeves plugin remove ID`. Install the 2.1 CLI. Reinstall each reviewed package, for example with `jeeves plugin install session_learning`. Do not copy a project setting as permission for unattended work.
4. Run `jeeves skill status`, then `jeeves skill setup`. Inspect any edited file yourself. Restart your host. In Claude Code or Pi, use `/jeeves:plugin`. In agy, use the CLI. See [host support](plugins.md#manage-plugins-from-a-session).
5. Check `jeeves --home HOME plugin status ID` and review the home configuration. To allow unattended work, run `jeeves --home HOME plugin schedule enable ID` as the main operator, then restart the watcher. To revoke the grant, use `schedule disable ID`. Session enablement is not a schedule grant.

## Upgrade from 1.x

1. Stop the 1.x watcher. Finish active reviews and reconcile outstanding Beads with their terminal receipts.
2. Preserve the old configuration, private cursor, skip records, job evidence, and output. A poll does not prove progress.
3. Run the 2.0 installer. Do not run `jeeves update` from 1.x. Its embedded installer expects three executables. Review any old helpers the installer reports. It does not remove them.
4. Install the official packages you need with `jeeves plugin install spring_cleaning` or `jeeves plugin install session_learning`. Core updates leave plugins unchanged.
5. Review `config/plugins/session_learning.json`, source roots, workspace, persona, and policy digest. Record an explicit `initial_since` from the last proven processed boundary or a deliberate operator choice. Do not copy grants or replay the old window.
6. Run `jeeves skill status` before `jeeves skill setup`. For the spring guide, run `jeeves skill setup spring_cleaning/spring-clean`. Inspect edited or obsolete loaders separately. Do not overwrite operator prompts.
7. Run `jeeves --home HOME plugin run session_learning check` for one check. To allow automatic reviews, run `jeeves --home HOME plugin schedule enable session_learning`.
