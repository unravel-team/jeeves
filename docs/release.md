# Publish a Jeeves release

## Build locally

Use a complete checkout and the Zig version in `build.zig.zon`. Run `make release`. This command runs the checks and tests before it writes two macOS archives and `SHA256SUMS` under `dist/`. It does not install, tag, push, or publish anything.

Each archive contains `jeeves`, `jeeves-spring-clean`, `jeeves-session-learning`, `LICENSE`, and `NOTICE`. The packager builds in a temporary directory with separate source and cache paths. The release test checks archive checksums, executable architecture, and builder information. It runs the main binary on the native architecture. Cross-compilation does not prove execution on the other architecture.

`VERSION` supplies the major and minor numbers. The patch number counts commits reachable from Git HEAD, including the root. For example, 20 commits with `VERSION` set to `1.0` give `1.0.20`. The public root starts a new count. Do not import old tags to preserve numbering. Do not reuse a version for different source.

## Install or upgrade

Choose a published tag. Replace the example below with that tag. Download and review the installer from the same tag before running it:

```sh
tag=v1.0.20
curl --proto '=https' -fsSL "https://raw.githubusercontent.com/unravel-team/jeeves/$tag/install.sh" -o install-jeeves.sh
less install-jeeves.sh
sh install-jeeves.sh "$tag"
```

Without a tag argument, the installer resolves the latest public release once. It downloads both the matching archive and its checksum list from that tag over HTTPS. Set `JEEVES_REPO=owner/repository` only for a trusted fork. No GitHub login or sudo is required. The installer checks for one matching SHA-256 entry before replacing any command. The checksum detects mismatched bytes, not a compromised publisher.

Add `~/.local/bin` to PATH if needed. Run each command with `--version` to check the installation. The installer does not change a Jeeves home or start agents.

## Offline test boundary

Installer tests replace the HTTPS transport with local fixtures. They test the archive, checksum, permission bits, and installed commands under disposable homes. They do not prove public hosting or account access.

## Maintainer review

Before publication, review the complete history, author addresses, license notices, archive contents, and corresponding source. Check the version on both supported Macs. Verify that the destination repository is empty and distinct from any private repository. Publish only after the owner approves that exact destination, commit, tag, and assets. Publish the source and build scripts at the same tag as the binaries.
