# Publish a Jeeves release

Release publication is a manual maintainer action. Building does not tag, push, publish, install, or change a running manager.
Run the publication commands only after the repository owner approves the release and its reachable history for sharing.
The installer uses each teammate's GitHub login to read the private `unravel-team/jeeves` repository.

## Prepare the source

Use complete repository history, Zig 0.17.0, and the test prerequisites listed in the [development guide](development.md#build-and-run).
No additional Zig packages or release tools are needed. The executable uses only the standard library.
Finish and describe the source changes with jj. Leave a fresh, empty working change above the release commit.
Do not publish builds from uncommitted edits.

From that checkout, run:

```sh
jj status
make format
make check
make test
```

If formatting changes files, commit those edits and create a fresh empty change before building.
`VERSION` contains `major.minor`. The patch number counts the release commit and its ancestors, excluding jj's synthetic root.
The version script counts Git HEAD in colocated jj and Git-only checkouts. It resolves committed `@-` in non-colocated jj workspaces.
Make refuses shallow or missing history rather than using a partial count.
A direct `zig build` reports `major.minor.0-unknown` unless you supply `-Dversion`. It is not a release build.
Different histories can have equal commit counts. Do not reuse a published version or tag.

## Build and inspect the assets

Run:

```sh
make release
make version
ls -lh dist/jeeves_*.tar.gz dist/SHA256SUMS
(cd dist && shasum -a 256 -c SHA256SUMS)
```

Jeeves runs only on macOS, including remote clients.
`make release` repeats the checks and tests, then uses Zig `ReleaseSafe` mode to build two macOS executables:

- `darwin/arm64`.
- `darwin/amd64`.

The target uses the same version stamp as `make build`.
Each `dist/jeeves_VERSION_OS_ARCH.tar.gz` archive contains the `jeeves` executable and `LICENSE`.
`dist/SHA256SUMS` lists the archive checksums for the current version.
Old archives can remain in `dist/`, but are excluded from `SHA256SUMS`. Publish only the two current macOS archives named below.
If `shasum` is unavailable, use `sha256sum -c SHA256SUMS`.
Zig supplies cross-compilation. No sudo, external cross compiler, or host service is involved.

The executable embeds its manager instructions, worker prompts, skills, operator guide, and TypeScript bridge.
No source checkout or separate bridge asset is needed after installation.
Intercom still requires Node and the installed pi-intercom package with its sibling tsx loader.
The [operator guide](../src/assets/instance.md#intercom-package-contract) defines that external package contract.
Installation does not download these tools, install skills, create a Jeeves home, enable dispatch, or change services.

No Linux archives are built or supported. Both local managers and remote clients require macOS.
The local interactive manager stack uses Rex or Herdr. Rex remains the default preference.
Cross-building proves compilation, not runtime behavior on every platform.
The installer tests use a native binary with substituted platform reports, not foreign executable emulation.
Run each native release binary on its target before claiming runtime validation there.

The project is licensed under the [GNU General Public License](../LICENSE), version 3 or (at your option) any later version.
SPDX-License-Identifier: `GPL-3.0-or-later`.

## Tag and publish after approval

The following commands change GitHub. Use the same clean checkout that built the archives.
Make sure that `gh auth status --hostname github.com` shows the maintainer account.
Make sure that `origin` points to `git@github.com:unravel-team/jeeves.git`.
Do not change visibility or add teammates until the owner approves the history for sharing.

If the repository does not exist, create it only after separate approval:

```sh
gh repo create unravel-team/jeeves --private
```

If `origin` does not exist locally, add it with `jj git remote add origin git@github.com:unravel-team/jeeves.git`.
If the private repository and `origin` already exist, skip both setup commands.

Review `jj status` and `jj diff` first. If the working change is not empty, stop.
Run this block from a clean jj checkout with full history:

```sh
(
  set -eu
  commit=$(jj --ignore-working-copy log -r @- --no-graph -T commit_id)
  version=$(scripts/release.sh build-version)
  tag=v$version
  gitdir=$(jj git root)
  test "$version" = "$(git --git-dir="$gitdir" show "$commit:VERSION").$(git --git-dir="$gitdir" rev-list --count "$commit")"
  arm64=jeeves_${version}_darwin_arm64.tar.gz
  amd64=jeeves_${version}_darwin_amd64.tar.gz
  (cd dist && shasum -a 256 -c SHA256SUMS)
  for asset in "$arm64" "$amd64"; do
    awk -v name="$asset" '$2 == name { n++ } END { exit n != 1 }' dist/SHA256SUMS
  done
  test "$(wc -l < dist/SHA256SUMS | tr -d '[:space:]')" = 2

  jj bookmark set main -r "$commit"
  jj git push --remote origin --bookmark main
  git --git-dir="$gitdir" tag -a "$tag" "$commit" -m "jeeves $version"
  git --git-dir="$gitdir" push origin "refs/tags/$tag"
  gh release create "$tag" --repo unravel-team/jeeves --verify-tag --latest \
    --title "jeeves $version" --generate-notes \
    "dist/$arm64" "dist/$amd64" dist/SHA256SUMS
)
```

Push only `main` and the new tag. Do not mirror the repository or push local workspace refs.
Make sure that GitHub uses `main` as its default branch before sharing the installer command.
In a Git-only checkout, get `commit` with `git rev-parse HEAD` and `gitdir` with `git rev-parse --absolute-git-dir`.
Replace the two jj bookmark commands with `git push origin "$commit:refs/heads/main"`.
Do not overwrite a published tag or its assets. Publish a new version for a repair.
Publication does not install the binary or restart a manager.

## Install or upgrade

Install [GitHub CLI](https://cli.github.com), then run `gh auth login` with an account that can read `unravel-team/jeeves`.
While the repository is private, use:

```sh
gh api repos/unravel-team/jeeves/contents/install.sh -H 'Accept: application/vnd.github.raw' | sh
```

The installer detects macOS and arm64 or amd64 from `uname`.
It refuses Linux and other systems with a macOS-only message before checking GitHub login or downloading assets.
It resolves the latest release once, then downloads that tag's archive and `SHA256SUMS` through `gh release download`.
It requires standard shell tools and either `sha256sum` or `shasum`.
It verifies the archive before extraction and replaces only `~/.local/bin/jeeves`, without sudo.
Replacement uses a staged file in the destination directory. Failed checksum checks preserve the existing executable.
Temporary files are removed after success or failure.

Repeat the command to upgrade. If `~/.local/bin` is not on PATH, the installer prints a warning.
Use your shell's normal PATH setup, then run `jeeves --version`.
An upgrade replaces the executable but does not restart existing manager or listener processes.
Any running-instance switch requires separate operator review.
Checksums detect damaged or mismatched downloads. They do not authenticate the publisher independently of GitHub.

To select a published tag, download the script and run it by path:

```sh
gh api repos/unravel-team/jeeves/contents/install.sh -H 'Accept: application/vnd.github.raw' > install-jeeves.sh
chmod +x install-jeeves.sh
./install-jeeves.sh v0.4.123
```

Replace `v0.4.123` with the desired published tag. Tags from before 0.4 can contain the Go implementation.
A missing login, release, platform asset, or checksum fails without replacing the existing executable.
If access fails, inspect `gh auth status --hostname github.com` and the account's repository access.

After the repository becomes public, its installer can also be fetched without authentication:

```sh
curl -fsSL https://raw.githubusercontent.com/unravel-team/jeeves/HEAD/install.sh | sh
```

This future public form still requires logged-in `gh` for the script's release-download contract.
It cannot read a private repository. Do not advertise it as usable before public access exists.

## Offline test boundary

`scripts/test-install.py` runs the executable installer with a fake `gh` on an isolated PATH.
It runs as part of `make test` and `zig build test`.
Local archives contain a real CLI built from this checkout. Real hash tools, tar extraction, and executable replacement run normally.
The cases cover both macOS asset names, latest and explicit tags, fresh and repeat installation, and PATH warnings.
If both checksum tools are available, the tests exercise both. Hosts with only one tool use that tool in both cases.
Failures cover missing or duplicate checksums, invalid checksums, corrupt downloads, login, release lookup, transport, unsupported platforms, and invalid tags.
Linux and other unsupported-system cases assert rejection before any GitHub invocation, even without a working GitHub login.
Tests assert that failed admission preserves an existing binary and that success delivers the embedded guide outside the checkout.
They also assert staging cleanup and the absence of skill, home, state, or service setup.
No test contacts GitHub, installs a host service, or reads an existing Jeeves home.
