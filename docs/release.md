# Publish a Jeeves release

## Build locally

Use a complete checkout and the Zig version in `build.zig.zon`. Run `make release`. This command runs the checks and tests before it writes one Apple Silicon macOS archive and `SHA256SUMS` under `dist/`. It does not install, tag, push, or publish anything.

Each archive contains `jeeves`, `jeeves-spring-clean`, `jeeves-session-learning`, `LICENSE`, and `NOTICE`. The packager builds in a temporary directory with separate source and cache paths. The release test checks archive checksums, executable architecture, and builder information. It runs the main binary on Apple Silicon macOS.

`VERSION` supplies the major and minor numbers. The patch number counts commits reachable from Git HEAD, including the root. For example, 20 commits with `VERSION` set to `1.0` give `1.0.20`. The public root starts a new count. Do not import old tags to preserve numbering. Do not reuse a version for different source.

## Install or upgrade

Choose a published tag. Replace the example below with that tag. Download and review the installer from the same tag before running it:

```sh
tag=v1.0.20
curl --proto '=https' -fsSL "https://raw.githubusercontent.com/unravel-team/jeeves/$tag/install.sh" -o install-jeeves.sh
less install-jeeves.sh
sh install-jeeves.sh "$tag"
```

For a private release, sign in with `gh auth login` and use an account with read access. Download the installer with `gh api -H 'Accept: application/vnd.github.raw+json' "repos/unravel-team/jeeves/contents/install.sh?ref=$tag" > install-jeeves.sh` instead of `curl`. Review it before running it.

Without a tag, the installer resolves the latest release once. It first tries public HTTPS, then authenticated `gh api`. Set `JEEVES_REPO=owner/repository` only for a trusted fork. Public releases need no GitHub login. Neither path uses sudo. The installer checks for one matching SHA-256 entry before replacing any command. The checksum detects mismatched bytes, not a compromised publisher.

Add `~/.local/bin` to PATH if needed. Run each command with `--version` to check the installation. The installer does not change a Jeeves home or start agents.

Run `jeeves update --check` to compare the installed and published versions. Run `jeeves update` to install a newer release beside the running command. Give an exact tag to install an older version. Text mode shows each step on stderr, including retries with `gh api` for private releases. After installation, Jeeves prints the release notes if they are available. With `--json`, the `release_notes` field contains the notes or `null`. If nothing was installed, Jeeves does not show notes.

Text commands such as `jeeves tasks` can show a cached update notice on stderr. The background lookup runs at most once per day. Set `JEEVES_NO_UPDATE_CHECK=1` to turn it off.

## Offline test boundary

Installer tests replace curl and gh with local fixtures. They test the archive, checksum, permission bits, and installed commands under disposable homes. They do not prove public hosting or account access.

## Maintainer review

Before publication, review the complete history, author addresses, license notices, archive contents, and corresponding source. Check the version on an Apple Silicon Mac. Verify that the destination repository is empty and distinct from any private repository. Publish only after the owner approves that exact destination, commit, tag, and assets. Publish the source and build scripts at the same tag as the binaries.
