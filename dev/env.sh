# Settings shared by the dev/ scripts (sourced, not run). Each can be overridden from the environment.

: "${KUBECONFIG:=/etc/rancher/k3s/k3s.yaml}"
export KUBECONFIG

# Names in the dev k3s (must match k8s/*.yaml)
NS_SITE=frappe-dev
NS_DB=erpnext-dev-db
BENCH=dev-bench
SITE_CR=dev-site
DB_NAME=erpnext_dev
IMAGE_REPO=localhost/erpnext-scripts-operator

# The dev site is named after this machine's tailnet hostname: nginx picks the site from the Host
# header, and `tailscale serve` is the only way in (see k8s/site.yaml).
: "${SITE_NAME:=$(tailscale status --json | jq -r '.Self.DNSName | rtrimstr(".")')}"
export SITE_NAME
# Plain HTTP on the tailnet (WireGuard already encrypts it). Not 443/80: k3s's Traefik load balancer
# takes those on every address of the box, the tailnet one included, and shadows tailscale serve.
# (HTTPS through tailscale serve also needs a Let's Encrypt certificate, which can take long to issue.)
: "${SERVE_PORT:=8080}"
SITE_URL="http://$SITE_NAME:$SERVE_PORT"

# Prod, read by restore-prod.sh over Tailscale SSH (only to take a backup)
: "${PROD_SSH:=admin@erpnext}"
: "${PROD_NS:=frappe-prod}"
: "${PROD_BENCH:=prod-bench}"
: "${PROD_SITE:=erp.d-trend.com}"

# kubectl exec into a running pod of one of the dev bench's components (gunicorn, scheduler, ...)
bench_pod() {
	kubectl -n "$NS_SITE" get pods -l "bench=$BENCH,component=$1" --field-selector=status.phase=Running \
		-o jsonpath='{.items[0].metadata.name}'
}

secret_value() { # <namespace> <secret> <key>
	kubectl -n "$1" get secret "$2" -o jsonpath="{.data.$3}" | base64 -d
}
