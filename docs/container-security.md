# Container security review

## Choosing a mode

| Task | What to grant | What the guest can do |
| --- | --- | --- |
| Inspect a checkout | `mima container` | Read everything mounted, including ignored files and Git history |
| Use an SSH key | Add `--ssh` | Ask Paprika for signatures through the forwarded socket |
| Run a trusted tool that needs a token | Supply a dedicated group | Read, copy and transmit every mounted value |
| Give an untrusted agent API access without revealing a token | No current file mode supports this | Keep the token out of the group and perform the operation on the Mac |

## Current boundary

Trust the Mac, the CLI resolved from PATH, Apple Container, and the image used for secret-bearing sessions. Inspect the checkout and prefer a separate clean copy. Read-only controls writes, not disclosure. A writable guest can change host Git metadata and code that later executes on the Mac. The launcher does not restrict network egress.

Mima checks mappings and Keychain names before launch. Host-scoped mappings are rejected because files cannot enforce HTTP destinations. This is a mapping-level safety check. Another mapping can reference the same secret. Group configuration and caller detection are not access-control policies.

The guest starts before the first value is read. Mima passes each value to the host Container CLI over stdin. The guest shell checks the tmpfs mount, uses exclusive creation and a private umask, and checks byte count. The command starts only after all transfers succeed. Files arrive one at a time. A guest may already possess an earlier value if a later transfer fails. The image supplies the shell and tools, so these checks assume a trusted image. The runtime handles plaintext. Output is unfiltered.

Stopping the guest removes the temporary mount. This cannot undo copies or invalidate a bearer token. A forced host exit or runtime failure can leave a session alive. Check `container list --all`, stop the named guest, and revoke any credential whose confidentiality is in doubt.

Paprika keeps Secure Enclave key material on the Mac. Any guest process that can access the socket can request signatures. The name, image and mount in the approval window describe a session, not the guest program. Review the operation and destination, avoid timed approvals and omit `--ssh` when it is unnecessary.

## Proposed broker for API access

Start with one operation, reading the status of a GitHub Actions run. This design is not implemented.

1. The developer approves a repository and an operation on the Mac. Use a dedicated credential scoped to that repository with [Actions read permission](https://docs.github.com/en/rest/actions/workflow-runs#get-a-workflow-run). Store it in a separate Keychain service accessible only to the broker. The CLI's generic read, export and mount paths must never resolve that credential, even with a different alias or an override flag.
2. Bind a private communication channel to this guest session. Treat every guest process as a potential caller. Keep the grant and policy outside the checkout. Begin with one approval per request and revoke the channel when the session ends.
3. Accept only a numeric run ID. Build the HTTPS request on the Mac from the approved repository and a fixed GitHub API endpoint. Reject redirects, arbitrary URLs, guest-supplied headers, writes and unrelated repositories. Never offer an unrestricted authenticated HTTP relay.
4. Return only validated run ID, status and conclusion. Exclude raw response headers, links, logs, artifacts and upstream error bodies. Log decisions without tokens or payloads. Avoid automatic fallback to file mounts.
5. Test denied scopes, replay after teardown, attempts to export the credential through every CLI path, and a synthetic upstream that echoes sensitive headers or redirects. Use a canary value and check guest-visible files, environment, output and errors.

The API provider still receives a bearer token. The broker keeps it on the host side of the guest boundary and limits what a guest can ask it to do. Follow [OWASP's tool authorization guidance](https://cheatsheetseries.owasp.org/cheatsheets/AI_Agent_Security_Cheat_Sheet.html) when extending the operation set.
