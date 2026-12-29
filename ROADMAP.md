# Roadmap

Mima is a local macOS tool for giving a command the credentials it needs. For coding agents, the goal is narrower access to specific operations, with credentials kept inside a trusted component. Today `run` gives real values to the launched process.

## Phase 1 — Everyday development

Implemented in the source tree

- [x] Create a user config with `mima init`. Never overwrite an existing file.
- [x] Scrub inherited variables by default. Keep `--scrub` for existing scripts, allow individual `--keep` entries and require `--inherit-env` for the full environment.
- [x] Reject empty or unknown groups, invalid mappings and missing executables before authentication. Show the resolved path in the authentication request.
- [x] Check Keychain names with `mima check` and preview a launch with `mima explain` without reading values.
- [x] Require explicit consent for unprotected CLI writes, including dotenv and MCP imports.
- [ ] Ship `mima container` with group files on guest tmpfs, opt-in Paprika forwarding, read-only checkout defaults and command passthrough.
- [x] Prepare a Developer ID signing, notarization and packaging target.

Before publishing

- [ ] Obtain a matching Developer ID provisioning profile, notarize and staple a release, verify installation and user presence on a clean Mac, then publish the archive and checksum.
- [ ] Exercise upgrades with existing MCP configurations and document any client-specific variables needed. Never restore full inheritance automatically.

The existing Keychain groups, caller-aware prompts, output masking, Claude sandbox settings and import tools remain supported. See the [usage guide](README.md) for exposure limits.

## Phase 2 — Delegated operations for agents

Start with a single task. Let an agent diagnose a failed GitHub Actions run in one approved repository without receiving a GitHub token.

1. Specify the trust boundary for local agents, same-user processes, writable checkouts and container clients. Protect policy and credentials independently of the repo. Agent detection supplies context only.
2. Implement one read-only integration. Enforce repository and operation restrictions inside the broker. Prevent the same credential from being exported through `run`, `env`, `secret get` or an override flag. Review returned logs for sensitive data.
3. Show the requesting client, repository, operation and duration in a native approval UI. Support allow-once, short grants and immediate revocation. Invalidate grants on policy changes. Avoid shell-wide unlocks.
4. Expose capability discovery and stable machine-readable errors to CLI and MCP clients. Keep a bounded local history of decisions without request bodies or credentials.
5. Test with Codex and Claude Code. Include denied writes, unexpected repositories, changed policy, expired grants and untrusted instructions. A denial must never silently fall back to raw environment access.

For Apple Container, evaluate a narrow broker connection from the guest. Reserve readable file mounts for trusted guests. A readable secret file still grants the guest the credential. Keep writable mounts explicit and test cleanup after interruption.

## Phase 3 — Optional storage providers

Consider resolving user-owned 1Password references alongside Keychain entries once the same disclosure rules can be enforced across providers. Keep the native Keychain path independent of other accounts and services.

## Deferred

Project discovery and shell hooks need explicit trust, reviewable changes and a policy store outside the checkout. A repository may request access but cannot approve itself. Avoid automatic secret exports on directory changes. Nix integration, cloud sync, team vaults and general-purpose CI secret management are outside the current scope.
