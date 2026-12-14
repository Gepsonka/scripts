#!/usr/bin/env bash
# Remove the dev copy: the site, its database and files, and the tailnet access. Images stay in k3s,
# so the next up.sh of the same commit skips the build.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=dev/env.sh
. dev/env.sh

sudo tailscale serve --http="$SERVE_PORT" off 2>/dev/null || true
kubectl -n "$NS_SITE" delete frappesite "$SITE_CR" --ignore-not-found --timeout=300s
kubectl delete -f dev/k8s/namespaces.yaml --ignore-not-found --timeout=600s
echo "==> dev copy removed"
