#!/usr/bin/env bash
# Opt-in. Requires a running Apple Container service. No real credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
bin="$(swift build --show-bin-path)/mima"
MIMA_TEST_APPLE_CONTAINER=1 swift test --filter ContainerIntegrationTests

# Exercise the compiled command path and signal handler outside XCTest.
dir=$(mktemp -d /private/tmp/mima-interrupt.XXXXXXXX)
name="mima-interrupt-$(uuidgen | tr '[:upper:]' '[:lower:]')"
pid=
cleanup() {
    if [[ -n "$pid" ]]; then kill -TERM "$pid" 2>/dev/null || true; fi
    if container inspect "$name" >/dev/null 2>&1; then
        container stop --time 1 "$name" >/dev/null || true
    fi
    rm -rf "$dir"
}
trap cleanup EXIT
cd "$dir"
"$bin" container --name "$name" --writable -- sh -ec 'touch ready; exec sleep 60' &
pid=$!
for ((i=0; i<300; i++)); do
    [[ -f ready ]] && break
    kill -0 "$pid" || exit 1
    sleep 0.1
done
[[ -f ready ]] || { echo "Guest did not start" >&2; exit 1; }
container inspect "$name" >/dev/null
kill -TERM "$pid"
status=0
wait "$pid" || status=$?
pid=
[[ "$status" == 143 ]] || { echo "Unexpected status $status" >&2; exit 1; }
container list --all >/dev/null
if container inspect "$name" >/dev/null 2>&1; then
    echo "Guest remained after termination" >&2
    exit 1
fi
echo "SIGTERM cleanup passed."
