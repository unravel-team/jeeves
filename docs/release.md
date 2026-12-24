# Publish a Jeeves release

## Build locally

Use a complete checkout and the Zig version in `build.zig.zon`. Run `make release`. This command runs the checks and tests before it writes separate Apple Silicon archives and checksums. It does not install, tag, push, or publish anything.

The core archive in `dist/` contains only `jeeves`, `LICENSE`, and `NOTICE`. Each plugin has its own directory named `<id>-v<version>` with an archive and `SHA256SUMS`. Each archive name ends in `-darwin_arm64.tar.gz`. Take the plugin version from its manifest, not from the core version. When you change an official plugin version, update its catalog entry in `src/plugin_release.zig`. Use a complete checkout with all published plugin tags. Packaging checks the manifest against the catalog. If the version already has a tag, the plugin directory, shared helpers, and build and packaging recipes must match that tag. Bump the manifest and catalog version before changing those inputs. Keep each published archive immutable: packaging refuses to replace a different plugin archive with the same name in the output directory. The release test installs both packages by name. Use `<id>-v<version>` for a plugin tag. If plugins share the core repository, keep the latest release pointer on the core tag. For example, publish the plugin from its release directory:

```sh
gh release create spring_cleaning-v1.0.0 spring_cleaning-1.0.0-darwin_arm64.tar.gz SHA256SUMS --latest=false
```

Run `scripts/test-release.py` to build and check temporary archives. On Apple Silicon, it installs both packages into a disposable home with the packaged core. No test publishes a release.

`VERSION` supplies the major and minor numbers. The patch number counts commits reachable from Git HEAD, including the root. For example, 20 commits with `VERSION` set to `2.0` give `2.0.20`. The public root starts a new count. Do not import old tags to preserve numbering. Do not reuse a version for different source.

## Install or upgrade

See [Install Jeeves](../INSTALL.md) for the latest release, a specific version, or a source build. For a 1.x installation, follow the [upgrade checklist](../INSTALL.md#upgrade-from-1x). For later upgrades, see [Update](../INSTALL.md#update) to compare versions or install a newer release.

## Offline test boundary

Installer tests replace curl and gh with local fixtures. They test the archive, checksum, permission bits, and installed commands under disposable homes. They do not prove public hosting or account access.

## Maintainer review

Before publication, review the complete history, author addresses, license notices, archive contents, and corresponding source. Make sure that the version matches the core tag on an Apple Silicon Mac. Make sure that the destination repository is empty and distinct from any private repository. Publish only after the owner approves that exact destination, commit, tag, and assets. Publish the source and build scripts at the same tag as the binaries.
