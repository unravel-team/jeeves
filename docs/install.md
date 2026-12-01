# Install Jeeves

## Install a release

Use an Apple Silicon Mac. The [README install command](../README.md#install) downloads the installer to a temporary file. For a private repository, it needs GitHub CLI with read access to `unravel-team/jeeves`. For public access, it can use `curl` without a login.

The installer selects the latest published release once. It tries public HTTPS first, then `gh api` for private access. It downloads the `darwin_arm64` archive and `SHA256SUMS` from the same release. It uses `sha256sum` or `shasum` to check the archive before replacing any executable. This check detects a damaged download. It is not an independent signature from the publisher.

By default, all three commands go in `~/.local/bin`. To choose another directory, set `BINDIR` in the installer environment. Installation needs no sudo or Zig. It does not create a Jeeves home, install skills, or start agents.

If a private download fails, run `gh auth status --hostname github.com`. Check that your account can read the repository and that the release has an archive and `SHA256SUMS`.

## Inspect and install a specific release

In a scratch directory, set `tag` to a published release. For example, in sh, Bash, or zsh:

```sh
tag=v1.1.42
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

This runs checks and tests before it builds and installs the three commands. To select another directory, use `make install BINDIR="$HOME/tools/bin"` instead.

## After installation

Run `jeeves --version`, then follow the [quick start](../README.md#quick-start). For later releases, see [Update](../README.md#update). Updating the binaries does not change your home or restart a running manager.

`jeeves update` installs beside the running executable. Use `jeeves update --json` for machine-readable output. The `release_notes` field contains the notes or `null`. To disable the daily background check for update notices, set `JEEVES_NO_UPDATE_CHECK=1`.
