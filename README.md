# mima

<p align="center">
  <img src="assets/mima-banner.png" alt="MIMA. Split Identity. Keep it real." width="780" />
</p>

<p align="center">
  <a href="https://github.com/klobucar/mima/actions/workflows/swift.yml"><img src="https://github.com/klobucar/mima/actions/workflows/swift.yml/badge.svg" alt="CI status"></a>
  <img src="https://img.shields.io/badge/swift-6.0%2B-orange.svg" alt="Swift 6.0+">
  <img src="https://img.shields.io/badge/macOS-15%2B-blue.svg" alt="macOS 15+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
</p>

**A Keychain-backed environment manager for macOS.** Store API keys, database URLs, and other secrets in the macOS Keychain. Give a command the variables it needs without exporting them into your shell. A properly signed build can unlock a group with one Touch ID or login password prompt.

[Install](#install) · [Quick start](#quick-start) · [Use with coding agents](#use-with-coding-agents) · [Apple Container](#apple-container) · [Import existing secrets](#import-existing-secrets) · [Commands](#commands)

## Install

**Upgrading** — `run` now scrubs the parent environment by default. Use `--keep NAME` for individual variables or `--inherit-env` to restore full inheritance. Existing `--scrub` commands still work. For previously imported MCP servers, add `--keep NAME` before the group for each remaining config variable they need.

mima is in alpha. It targets macOS 15 or later and builds from source with Swift 6.0 or later.

```sh
git clone https://github.com/klobucar/mima.git
cd mima
make install SIGNING_IDENTITY="Apple Development: Your Name (XXXXXXXXXX)"
mima doctor
```

For Touch ID protection, use an **Apple Development** signing identity and a matching **macOS development provisioning profile** from a paid Apple Developer team. Run `security find-identity -v -p codesigning` to find the identity. In Xcode, building a macOS app with your team selected and automatic signing enabled creates a profile that mima's build can find. You can also pass `PROFILE=/path/to/profile.provisionprofile` to `make install`.

The signed install puts `Mima.app` in `/usr/local/libexec/mima/` and links `/usr/local/bin/mima` to it. Use `PREFIX=` to change the install location. Run `mima doctor` to verify that protected storage works.

**Ad-hoc install.** Plain `make install` uses the legacy login Keychain. This build refuses writes unless you pass `--allow-unprotected` to `secret add`, `secret update`, `import` or `mcp import --apply`. The flag never downgrades a protected build. Legacy items are encrypted at rest and readable without a prompt by processes running as you while the Keychain is unlocked. If you later switch to a protected build, have the original values on hand. Use `mima doctor` to find unprotected entries, then remove and re-add each one under the signed build.

## Quick start

This example gives the Claude Code CLI one API key. `mima secret add` prompts for the value without echoing it.

```sh
mima init
mima secret add anthropic-key
mima group link agent-claude ANTHROPIC_API_KEY anthropic-key
mima check agent-claude
mima explain agent-claude -- claude
mima run agent-claude -- claude
```

A **secret** is a named Keychain entry. A **group** maps environment variable names, such as `ANTHROPIC_API_KEY`, to those entries. Group mappings live in `~/.mima.yaml` and contain secret names. One secret can belong to multiple groups.

To rotate a key, run `mima secret update anthropic-key`. Existing group mappings continue to use that entry. Use `mima group list` to see the mappings or `mima secret list` to see the stored names.

Use the same pattern for scripts and other tools. For example, `mima run staging -- ./deploy.sh` loads the `staging` group for the deployment script.

## Use with coding agents

Launch agents with `mima run` to give them a group and a small set of inherited variables, such as `PATH`, `HOME`, and `TERM`. Pass an extra variable explicitly with `--keep VAR`. The [run reference](#mima-run) lists which variables are carried through.

### Claude Code credential masking

With a Claude Code version that supports sandbox credential settings, use `--claude` to control how sandboxed Bash commands receive group variables.

```sh
mima secret add gh-agent-readonly
mima group link agent-claude GH_TOKEN gh-agent-readonly --host api.github.com
mima run --claude agent-claude -- claude
```

A variable linked with `--host` appears as a placeholder to sandboxed Bash. Claude Code's proxy substitutes the real value for requests to the listed hosts using its experimental `sandbox.network.tlsTerminate` setting. Group variables without a host are withheld from sandboxed Bash. Repeat `--host` to allow multiple hosts.

mima passes these settings via `claude --settings`. Use `claude` as the executable and put any other Claude settings in user settings. Claude Code itself receives the real values. Hooks and local MCP servers run outside the sandbox and can access the credentials available to them.

### When an agent invokes mima

With a protected build, the unlock prompt names the requested secrets and caller, and flags recognized coding agents. `mima env` and `mima secret get` require a terminal and refuse to print values when they detect an agent, unless invoked with `--force`. The [security model](#security-model) describes the limits of these checks.

## Apple Container

Run `mima container` from a checkout to open a disposable Linux shell in `/workspace`. The directory is read-only by default. Install [Apple Container](https://github.com/apple/container) and start it with `container system start`. The examples were tested with Container 1.8.0.

```sh
mima container                              # Shell with no secrets or SSH agent
mima container --name dev --ssh             # Forward Paprika only
mima container -- ls -la                    # Run a command and return its exit code
```

Use a trusted image containing the tools you need. The default `debian:bookworm-slim` provides a basic shell. For example, if your local development image includes Git and OpenSSH, use `mima container --image my-dev:latest --ssh -- git status`. Mima overrides the image entrypoint and needs `/bin/sh`, `sleep infinity`, `cat` and `wc`.

### Mount a group as files

```sh
mima group link guest GH_TOKEN gh-agent-readonly
mima group link guest API_KEY api-dev
mima container --dry-run --name dev --ssh guest
mima container --name dev --ssh guest -- ls -l /run/secrets
```

The [original shell example](examples/container-shell.sh) now delegates to this command. Update old guest scripts from `/run/secrets/gh_token` to `/run/secrets/GH_TOKEN`.

The example assumes both named secrets already exist. Each variable name becomes a filename, preserving case. The guest gets `/run/secrets/GH_TOKEN` and `/run/secrets/API_KEY`. Values are streamed over stdin into private mode-0600 files on guest tmpfs. Mima does not put them in the host or guest launch environment, command arguments, image or checkout. Binary data and trailing newlines are preserved. A tool that only accepts environment variables can read its file for a single invocation inside the guest, for example `GH_TOKEN="$(cat /run/secrets/GH_TOKEN)" gh auth status`.

```text
mima container [--dry-run] [--name NAME] [--image IMAGE] [--writable] [--ssh] [GROUP] [-- COMMAND ARG...]
```

- `--dry-run` previews the image, mounts, forwarding and executable without accessing the Keychain or launching Container. Use `mima check GROUP` to check names.
- `--name` gives the guest a recognizable ID. By default mima generates a unique name. Names use 1–63 lowercase ASCII letters, digits and hyphens, starting with a letter or digit.
- `--writable` lets guest processes modify files on the Mac, including Git metadata. Even a read-only mount exposes untracked files, dotenv files and Git history. Use a clean checkout.
- `--ssh` forwards only `~/.paprika/agent.sock`. Any guest process with socket access can request signatures. Paprika builds with Apple Container support can show the name, image and workspace alongside the runtime. Those hints cannot identify the guest process. Prefer one-time approvals and end active timed approvals before forwarding.

Use a trusted Container CLI on your PATH and a trusted image. The runtime handles plaintext and the guest can read and transmit mounted credentials. Mima refuses groups containing `--host` mappings because a file cannot enforce a destination. Guest output is unfiltered. Mima stops the guest on exit, including when setup fails after launch. After a crash or forced kill, use `container list` and `container stop NAME` to check for and stop leftover sessions.

See the [container security review](docs/container-security.md) for trust assumptions, cleanup and the proposed credential broker. To exercise the real runtime, run `scripts/test-container.sh` on a Mac with Apple Container running. It uses a disposable checkout, synthetic secrets and a mock socket. It may pull the default Debian image. Regular `swift test` skips the live test.

## Import existing secrets

### From a dotenv file

```sh
mima import .env --group myapp
```

Each entry becomes a Keychain secret and a mapping in `myapp`. For example, `STRIPE_KEY` becomes `myapp-stripe-key`. Use `--prefix` to choose a different secret name prefix and `--overwrite` to replace existing values. The parser handles `export`, comments, and multiline quoted values. It treats variable references such as `${VAR}` as literal text. The original file stays on disk. Rotate any values from a file that was committed or shared.

### From MCP server configs

```sh
mima mcp import                  # Preview the changes
mima mcp import --apply          # Quit the owning app before applying
mima mcp import --apply --inherit-env  # Optional full inheritance
```

mima scans `~/.claude.json` (including project servers), `./.mcp.json`, Claude Desktop's `claude_desktop_config.json`, and `~/.cursor/mcp.json`. It moves literal credentials from local stdio servers into Keychain groups and rewrites their launch commands to use `mima run`.

Use `--config <path>` to target a specific file or `--all` to import every literal environment value. By default, variables still listed in the config are passed through with `--keep`. Before rewriting a file, mima saves a mode-0600 backup containing the original plaintext. After verifying the servers work, remove the backups and rotate any credentials from configs that were committed, shared, or synced.

## Commands

### Preflight

- `mima init` creates an empty `~/.mima.yaml` if absent. Linking a group also creates the file.
- `mima check <group>` validates mappings and checks the Keychain account names visible to this build. A missing entry produces a nonzero exit. This cannot guarantee a later unlock.
- `mima explain [run flags] <group> -- <command> [args...]` shows the working directory, resolved executable, inherited variable names, storage mode and mappings. It does not launch the command, display arguments or read secret values.

### `mima secret`

```text
mima secret add <name> [--stdin]
mima secret update <name> [--stdin]
mima secret list
mima secret get <name> [--export] [--force]
mima secret rm <name>
```

`add` and `update` prompt without echo. For values of 8 KiB or more or input from another command, pass `--stdin`. It strips one trailing newline. `get --export` prints a shell-quoted export, deriving the variable name from the secret name. For example, `anthropic-key` becomes `ANTHROPIC_KEY`.

### `mima group`

```text
mima group link <group> <ENV_VAR> <secret-name> [--host <hostname>]
mima group unlink <group> <ENV_VAR>
mima group rm <group>
mima group list
```

`unlink` and `rm` remove mappings and leave the Keychain entries available for other groups. Here is what the mapping from the quick start looks like in `~/.mima.yaml`.

```yaml
groups:
  agent-claude:
    ANTHROPIC_API_KEY: anthropic-key
```

### `mima run`

```text
mima run <group> -- <command> [args...]
mima run --inherit-env <group> -- <command> [args...]
mima run --keep <VAR> <group> -- <command> [args...]
mima run --mask <group> -- <command> [args...]
mima run --claude <group> -- claude [args...]
```

Put mima flags before the group name and command arguments after `--`. If the group is missing or empty, mima exits with an error before starting the command. Mima resolves the initial executable against the calling PATH before authentication. Group values take precedence in the child, including any PATH used by descendants.

- **`--scrub`** (default) limits inherited variables to `PATH`, `HOME`, `USER`, `LOGNAME`, `SHELL`, `TERM`, `TMPDIR`, `LANG`, `TZ`, and `LC_*`. Use repeatable `--keep VAR` to carry through additional variables, such as `SSH_AUTH_SOCK`.
- **`--inherit-env`** passes the entire parent environment, including unrelated credentials. It conflicts with `--scrub` and `--keep`.
- **`--mask`** redacts raw and JSON-escaped group secret values of at least four bytes in stdout and stderr, replacing them with `<mima:NAME>`. mima stays running to filter the output, and the command sees pipes for stdout and stderr. This can affect colors and full-screen terminal apps.
- **`--claude`** configures [Claude Code credential masking](#claude-code-credential-masking). Use it without `--mask`.

### `mima env`

```sh
eval "$(mima env <group>)"
```

Replace `<group>` with your group name. `mima env` prints shell-quoted exports. Evaluating them sets the variables in your current shell, where later commands can inherit them. Use `mima run` to scope credentials to a command and its descendants.

### `mima doctor`

```sh
mima doctor
```

Checks signing and Keychain entitlements, tests protected storage by writing and deleting a temporary item, and reports unprotected secrets and group mappings that point to missing secrets. The storage check runs without prompting for Touch ID.

## Security model

A protected install stores secrets in the macOS data protection Keychain with a user-presence requirement. `mima run` uses a single authentication context for the group and passes the values directly in the command's environment. The calling shell receives no new variables.

Commands and their descendants can read the credentials they receive. `--scrub` limits environment inheritance. The process still has access to files, sockets, and other resources available to your account. Caller detection is best effort, and output redaction covers the supported representations of a secret. Review the requested secrets and caller before approving an unlock.

## Roadmap

Next up are signed distribution and scoped, read-only GitHub operations for agents. See [ROADMAP.md](ROADMAP.md).

### Release packaging

Maintainers with a matching Developer ID Application provisioning profile and a configured notarytool Keychain profile can run the following to submit the signed app to Apple and create a stapled archive at `.build/release/Mima.zip`. Publishing the archive is a separate step.

```sh
make release SIGNING_IDENTITY="Developer ID Application: Your Name (XXXXXXXXXX)" PROFILE=/path/to/distribution.provisionprofile NOTARY_PROFILE=mima-notary
```

## Related

[Paprika](https://github.com/klobucar/paprika) is a Secure Enclave SSH agent by the same author.

## License

[MIT](LICENSE)
