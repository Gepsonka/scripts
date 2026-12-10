#!/usr/bin/env bash
# The Frappe and ERPNext versions the production image is built from. This is the ONE place both
# CI (ci.yml, tests the app against them) and the image build (docker-build.yml) read them from,
# so what CI tests is what gets deployed:
#   Frappe:  the `ARG FRAPPE_BRANCH=` defaults in docker/Dockerfile (every stage's copy must agree)
#   ERPNext: the erpnext entry in docker/apps.json.template
# To upgrade, change both files in a PR; CI then runs the tests against the new versions.
#
# Prints `frappe=<tag>` and `erpnext=<tag>`, ready to append to $GITHUB_OUTPUT. Fails (exit 1)
# when the pins are missing or disagree.
set -euo pipefail
cd "$(dirname "$0")/../.."

mapfile -t frappe < <(sed -n 's/^ARG FRAPPE_BRANCH=//p' docker/Dockerfile | sort -u)
if [ "${#frappe[@]}" -ne 1 ] || [ -z "${frappe[0]}" ]; then
	echo "docker/Dockerfile: the ARG FRAPPE_BRANCH defaults are missing or disagree: ${frappe[*]:-none}" >&2
	exit 1
fi

if ! erpnext=$(jq -er '[.[] | select(.url | test("/erpnext(\\.git)?$")) | .branch]
	| if length == 1 then .[0] else error("expected exactly one erpnext entry") end' docker/apps.json.template); then
	echo "docker/apps.json.template: no single erpnext entry with a branch" >&2
	exit 1
fi

echo "frappe=${frappe[0]}"
echo "erpnext=$erpnext"
