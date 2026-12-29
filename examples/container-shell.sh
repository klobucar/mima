#!/bin/bash
# Run from the repo root. A token group should contain only GH_TOKEN.
set -euo pipefail
usage() {
    echo "usage: container-shell.sh [--dry-run] [--name NAME] [--image IMAGE] [--ssh] [GROUP [IMAGE]]" >&2
    exit 64
}
forward=false
preview=false
name=
image=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ssh) forward=true ;;
        --dry-run) preview=true ;;
        --name)
            [[ $# -ge 2 && -z "$name" && "$2" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || usage
            name=$2
            shift ;;
        --image)
            [[ $# -ge 2 && -z "$image" && -n "$2" && "$2" != -* ]] || usage
            image=$2
            shift ;;
        -*) usage ;;
        *) break ;;
    esac
    shift
done
[[ $# -le 2 ]] || usage
group=${1:-}
[[ -n "$group" || "$forward" == true ]] || usage
if [[ $# -eq 2 ]]; then
    [[ -z "$image" && -n "$2" && "$2" != -* ]] || usage
    image=$2
fi
image=${image:-debian:bookworm-slim}
# Keep the original example's arguments while using the native lifecycle.
# The token file now follows the mapping name exactly (/run/secrets/GH_TOKEN).
args=(container --image "$image")
if [[ -n "$name" ]]; then args+=(--name "$name"); fi
if [[ "$forward" == true ]]; then args+=(--ssh); fi
if [[ "$preview" == true ]]; then args+=(--dry-run); fi
if [[ "${MIMA_WRITABLE:-0}" == 1 ]]; then args+=(--writable); fi
if [[ -n "$group" ]]; then args+=("$group"); fi
exec mima "${args[@]}"
