#!/usr/bin/env bash
# Replace the dev site's data with a fresh copy of prod's, then migrate it with the dev image: the
# same step prod runs when this image is released. Needs a running dev site (up.sh) and Tailscale SSH
# to prod. Prod is only read: the backup is written to a temporary folder in a prod pod (not prod's
# backups folder, so its backup history is untouched), copied here and deleted there.
#
# The copy holds real customer data, and can't reach anyone from dev:
#   - mute_emails and pause_scheduler are set before the data is loaded, so nothing is sent or run;
#   - every Email Account (incoming and outgoing) and Webhook is disabled;
#   - the dev site keeps its own encryption key, so passwords stored in prod settings don't decrypt.
# Prod users keep their prod passwords. Administrator gets the dev password (see README.md).
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=dev/env.sh
. dev/env.sh

work=$(mktemp -d)
remote_dir="/tmp/devcopy-$(date +%Y%m%d%H%M%S)"

# Run a bash command in prod's gunicorn pod
prod() {
	ssh -o BatchMode=yes "$PROD_SSH" \
		"sudo k3s kubectl -n $PROD_NS exec deploy/$PROD_BENCH-gunicorn -- bash -c $(printf %q "$1")"
}
cleanup() {
	prod "rm -r $remote_dir" 2>/dev/null || true
	rm -r "$work"
}
trap cleanup EXIT

# ---- 1. backup on prod, copied here ------------------------------------------------------
echo "==> backing up $PROD_SITE on prod"
prod "mkdir $remote_dir && bench --site $PROD_SITE backup --with-files --compress --backup-path $remote_dir >/dev/null"
# kubectl exec streams from prod reset after a few MB, so each file comes over in 1 MB pieces
for f in $(prod "cd $remote_dir && ls *-database.sql.gz *-files.tgz"); do
	size=$(prod "stat -c %s $remote_dir/$f")
	sum=$(prod "sha256sum $remote_dir/$f" | cut -d' ' -f1)
	for ((i = 0; i < (size + 1048575) / 1048576; i++)); do
		prod "dd if=$remote_dir/$f bs=1M skip=$i count=1 status=none | base64 -w0" | base64 -d >>"$work/$f"
	done
	echo "$sum  $work/$f" | sha256sum -c --quiet - && echo "    $f ($size bytes)"
done

# ---- 2. load it into the dev site --------------------------------------------------------
gunicorn=$(bench_pod gunicorn)
bench() { kubectl -n "$NS_SITE" exec "$gunicorn" -- bench --site "$SITE_NAME" "$@"; }
sql() {
	kubectl -n "$NS_DB" exec -i statefulset/erpnext-mariadb -- \
		mariadb -uroot -p"$(secret_value "$NS_DB" erpnext-credentials mysql-root-password)" "$@"
}

echo "==> muting the dev site"
bench set-config -p mute_emails 1
bench set-config -p pause_scheduler 1
bench set-config host_name "https://$SITE_NAME"

echo "==> loading the database"
sql -e "DROP DATABASE IF EXISTS \`$DB_NAME\`; CREATE DATABASE \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
gunzip -c "$work"/*-database.sql.gz | sql "$DB_NAME"
sql "$DB_NAME" -e "UPDATE \`tabEmail Account\` SET enable_incoming = 0, enable_outgoing = 0, default_incoming = 0, default_outgoing = 0;
	UPDATE tabWebhook SET enabled = 0;"

echo "==> loading the files"
for f in "$work"/*-files.tgz; do
	# entries are ./<prod site>/{public,private}/files/...; put them under the dev site
	kubectl -n "$NS_SITE" exec -i "$gunicorn" -- \
		tar -xzf - -C sites --transform "s|^\./$PROD_SITE/|./$SITE_NAME/|" <"$f"
done

# ---- 3. migrate with the dev image, as a release would on prod -----------------------------
echo "==> migrating"
bench migrate
bench set-admin-password "$(secret_value "$NS_SITE" dev-site-admin-password password)" >/dev/null
bench clear-cache

echo "==> dev now holds prod's data from $(basename "$work"/*-database.sql.gz | cut -d- -f1): https://$SITE_NAME"
