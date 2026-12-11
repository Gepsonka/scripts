#!/usr/bin/env bash
# Build the ERPNext image from this checkout and deploy it as the dev copy of prod on this machine's
# k3s. Idempotent: run it again after every change. A new commit gets a new image tag; the operator
# then re-inits the bench and re-runs the site init as an upgrade (bench migrate), the same way prod
# rolls out a release. See README.md.
#
#   dev/up.sh            build (unless this commit's image is already in k3s) and deploy
#   dev/up.sh --rebuild  build even so
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=dev/env.sh
. dev/env.sh

# ---- image -------------------------------------------------------------------------------
# named after the last commit that changed the image (anything outside dev/), so commits that only
# touch these scripts don't rebuild; uncommitted changes get their own tag, so the operator sees a new image
tag="dev-$(git log -1 --format=%h -- . ':!dev')"
git diff --quiet HEAD -- . ':!dev' || tag="$tag-dirty-$(date +%s)"

if [ "${1:-}" != "--rebuild" ] && sudo k3s ctr -n k8s.io images ls -q | grep -qxF "$IMAGE_REPO:$tag"; then
	echo "==> $IMAGE_REPO:$tag is already in k3s, not building (--rebuild to force)"
else
	frappe=$(.github/scripts/pinned-versions.sh | sed -n 's/^frappe=//p')
	apps=$(mktemp)
	trap 'rm -f "$apps"' EXIT
	cp docker/apps.json.template "$apps"

	echo "==> building $IMAGE_REPO:$tag (frappe $frappe)"
	# Same build as .github/workflows/docker-build.yml: base image, then the operator variant on top
	podman build -f docker/Dockerfile \
		--secret id=apps_json,src="$apps" \
		--build-arg FRAPPE_PATH=https://github.com/frappe/frappe \
		--build-arg FRAPPE_BRANCH="$frappe" \
		--build-arg CACHE_BUST="$tag" \
		-t "localhost/erpnext-scripts:$tag" .
	podman build -f docker/Dockerfile.operator \
		--build-arg BASE_IMAGE="localhost/erpnext-scripts:$tag" \
		-t "$IMAGE_REPO:$tag" .

	echo "==> importing it into k3s"
	podman save "$IMAGE_REPO:$tag" | sudo k3s ctr -n k8s.io images import -
fi
export IMAGE_TAG=$tag
render() { envsubst '${IMAGE_TAG} ${SITE_NAME}' <"$1"; }
apply() { kubectl apply --server-side --force-conflicts -f -; }

# ---- namespaces and secrets (generated once, kept across runs) ---------------------------
echo "==> namespaces and secrets"
apply <dev/k8s/namespaces.yaml

rnd() { openssl rand -base64 24 | tr -d '/+='; }
if ! kubectl -n "$NS_DB" get secret erpnext-credentials >/dev/null 2>&1; then
	db_password=$(rnd)
	kubectl -n "$NS_DB" create secret generic erpnext-credentials \
		--from-literal=mysql-root-password="$(rnd)" --from-literal=site-db-password="$db_password"
	kubectl -n "$NS_SITE" delete secret dev-site-db --ignore-not-found
fi
if ! kubectl -n "$NS_SITE" get secret dev-site-db >/dev/null 2>&1; then
	kubectl -n "$NS_SITE" create secret generic dev-site-db \
		--from-literal=host="erpnext-mariadb.$NS_DB.svc.cluster.local" --from-literal=port=3306 \
		--from-literal=database="$DB_NAME" --from-literal=username="$DB_NAME" \
		--from-literal=password="$(secret_value "$NS_DB" erpnext-credentials site-db-password)"
fi
kubectl -n "$NS_SITE" get secret dev-site-admin-password >/dev/null 2>&1 ||
	kubectl -n "$NS_SITE" create secret generic dev-site-admin-password --from-literal=password="$(rnd)"
kubectl -n "$NS_SITE" get secret dev-site-encryption-key >/dev/null 2>&1 ||
	kubectl -n "$NS_SITE" create secret generic dev-site-encryption-key \
		--from-literal=encryption_key="$(python3 -c 'import base64,os; print(base64.urlsafe_b64encode(os.urandom(32)).decode())')"

# ---- mariadb, bench, site (same order as prod's nixos/modules/erpnext/bootstrap.sh) --------
echo "==> mariadb and bench ($IMAGE_REPO:$tag)"
render dev/k8s/base.yaml | apply
kubectl -n "$NS_DB" rollout status statefulset/erpnext-mariadb --timeout=300s
kubectl -n "$NS_SITE" wait "frappebench/$BENCH" --timeout=1200s \
	--for=jsonpath='{.status.initializedImage}'="$IMAGE_REPO:$tag"

echo "==> site $SITE_NAME (init or upgrade)"
render dev/k8s/site.yaml | apply
kubectl -n "$NS_SITE" wait "frappesite/$SITE_CR" --timeout=1200s \
	--for=jsonpath='{.status.observedSiteVersion}'="$tag"
kubectl -n "$NS_SITE" wait "frappesite/$SITE_CR" --timeout=600s --for=jsonpath='{.status.phase}'=Ready

# ---- access: tailnet only ----------------------------------------------------------------
nginx=$(kubectl -n "$NS_SITE" get svc "$BENCH-nginx" -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}')
sudo tailscale serve --bg --http="$SERVE_PORT" "http://$nginx" >/dev/null

echo "==> up: $SITE_URL (image $tag)"
echo "    Administrator password: dev/env.sh then: secret_value $NS_SITE dev-site-admin-password password"
echo "    A fresh site has no data; dev/restore-prod.sh loads a copy of prod's."
