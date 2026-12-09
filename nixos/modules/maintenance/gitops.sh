# erpnext-gitops: the server follows the release tags of github.com/$REPO (timer in default.nix).
#   1. newest tag matching $TAG_PATTERN (version order), only if its commit is on $BRANCH. New? build its
#      flake ($DIR) for this host. Same system as now (nothing in nixos/ changed) = done
#   2. switch. erpnext-bootstrap re-applies the Kubernetes manifests: a new image in image.json re-inits the
#      bench, then upgrades the site (bench migrate + cache clear)
#   3. ERPNext image unchanged: wait until there is no new health problem, otherwise ROLL BACK.
#      Image changed: wait for the site upgrade and check the site, its assets and health. No rollback:
#      the database is already migrated for the new image.
#   4. reboot only when kernel/initrd changed (and REBOOT=1)
# Reports to healthchecks (<host>-deploy): ok every run, fail with the log. A failed release is not retried;
# the next tag is. writeShellApplication adds `set -euo pipefail`.
set -E

state="$STATE_DIRECTORY"
log=$(mktemp)
trap 'rm -f "$log"' EXIT
trap 'say "FAILED at line $LINENO"; erpnext-ping deploy fail <"$log"' ERR
say() { echo "$*" | tee -a "$log"; }
run() { "$@" 2>&1 | tee -a "$log"; }
# stable problem keys, see health.sh
problems() { { erpnext-health || true; } | cut -d: -f1 | sort -u; }

# returns once health has no problem beyond $1 in two checks in a row, fails after HEALTH_TIMEOUT seconds
wait_healthy() {
  local before="$1" deadline=$(($(date +%s) + HEALTH_TIMEOUT)) good=0 new=""
  while [ "$(date +%s)" -lt "$deadline" ]; do
    sleep 30
    new=$(comm -13 <(printf '%s\n' "$before") <(problems))
    if [ -z "$new" ]; then
      good=$((good + 1))
      [ "$good" -ge 2 ] && return 0
    else
      good=0
    fi
  done
  say "new problems after the switch:"
  say "$new"
  return 1
}

# the site upgrade job the operator (re)creates after the site-version annotation changed at $1 (epoch)
wait_site_upgrade() {
  local since="$1" deadline=$(($(date +%s) + 900)) created
  while :; do
    created=$(kubectl -n "$NS" get job "$SITE-init" -o jsonpath='{.metadata.creationTimestamp}' 2>/dev/null || true)
    [ -n "$created" ] && [ "$(date -d "$created" +%s)" -ge "$since" ] && break
    [ "$(date +%s)" -lt "$deadline" ] || { say "no new $SITE-init job appeared"; return 1; }
    sleep 10
  done
  run kubectl -n "$NS" wait --for=condition=complete "job/$SITE-init" --timeout=900s &&
    run kubectl -n "$NS" wait --for=jsonpath='{.status.phase}'=Ready "frappesite/$SITE" --timeout=300s
}

# the site answers and all its assets load (even if that was broken before), and no other new problem
verify_site() {
  local before="$1" now bad
  now=$(problems)
  bad=$( { comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$now"); grep -E '^erpnext-(http|assets)$' <<<"$now" || true; } | sort -u | sed '/^$/d')
  [ -z "$bad" ] && return 0
  say "problems on the new image:"
  say "$bad"
  return 1
}

# exit 4 = "some unit failed", also when it had already failed before: health judges new failures
switch() {
  local rc=0
  run "$1/bin/switch-to-configuration" switch || rc=$?
  [ "$rc" -eq 0 ] || [ "$rc" -eq 4 ]
}

# the image a built system deploys (modules/erpnext), and the tag the site was last upgraded to
image_of() { cat "$1/etc/erpnext/image" 2>/dev/null || true; }
site_version() {
  kubectl -n "$NS" get frappesite "$SITE" -o jsonpath='{.metadata.annotations.frappe\.io/site-version}' 2>/dev/null || true
}

exec 9>/run/erpnext-maintenance.lock
flock -n 9 || { echo "another deploy is running"; exit 0; }

# the newest release tag and the commit it points to (an annotated tag is listed twice, "<tag>^{}" is the commit).
# An outage of GitHub is not a failed deploy: skip the round (the watchdog covers the server).
refs=$(git ls-remote --tags "https://github.com/$REPO" "refs/tags/$TAG_PATTERN") ||
  { echo "github.com/$REPO unreachable, next round"; exit 0; }
tag=$(awk '{ print $2 }' <<<"$refs" | { grep -v '\^{}$' || true; } | sed 's#^refs/tags/##' | sort -V | tail -n 1)
if [ -z "$tag" ]; then
  echo "no release tag ($TAG_PATTERN) yet, nothing to deploy" | erpnext-ping deploy ok
  exit 0
fi
rev=$(awk -v t="refs/tags/$tag^{}" '$2 == t { print $1 }' <<<"$refs")
[ -n "$rev" ] || rev=$(awk -v t="refs/tags/$tag" '$2 == t { print $1 }' <<<"$refs")
current=$(readlink -f /run/current-system)

if [ "$rev" = "$(cat "$state/deployed" 2>/dev/null || true)" ]; then
  echo "at $rev" | erpnext-ping deploy ok
  exit 0
fi
if [ "$rev" = "$(cat "$state/failed" 2>/dev/null || true)" ]; then
  # an image deploy that failed stays switched in; it counts as deployed once the site is healthy on it
  if [ "$(cat "$state/unverified" 2>/dev/null || true)" = "$current" ] && verify_site "" >/dev/null; then
    echo "$rev" >"$state/deployed"
    rm -f "$state/failed" "$state/unverified"
    echo "$rev is healthy now" | erpnext-ping deploy ok
    exit 0
  fi
  erpnext-ping deploy fail <"$state/failed.log"
  exit 1
fi

fail() {
  say "$1"
  echo "$rev" >"$state/failed"
  cp "$log" "$state/failed.log"
  erpnext-ping deploy fail <"$log"
  exit 1
}

say "release $tag ($REPO@$rev), running $current"
erpnext-ping deploy start </dev/null

# only commits that are on $BRANCH: a tag on a feature branch or a fork-like detour never reaches prod.
# compare BRANCH...rev: "behind" or "identical" = rev is an ancestor of BRANCH.
cmp=$(curl -fsS -m 20 -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/$REPO/compare/$BRANCH...$rev" | jq -r .status) ||
  { echo "GitHub API unreachable, next round"; exit 0; }
case "$cmp" in
  behind | identical) ;;
  *) fail "tag $tag ($rev) is not on $BRANCH (compare status: $cmp), not deploying it" ;;
esac

new=$(nix build --no-link --print-out-paths \
  "github:$REPO/$rev?dir=$DIR#nixosConfigurations.$HOST_NAME.config.system.build.toplevel" 2> >(tee -a "$log" >&2)) ||
  fail "build of $rev FAILED, still running $current"

if [ "$new" = "$current" ]; then
  echo "$rev" >"$state/deployed"
  say "nothing to do, $tag builds the running system"
  erpnext-ping deploy ok <"$log"
  exit 0
fi

new_image=$(image_of "$new")
old_tag=$(site_version)
before=$(problems)
switched_at=$(date +%s)
nix-env -p /nix/var/nix/profiles/system --set "$new"

# a new tag changes the site-version annotation, which makes the operator run the site upgrade
if [ -n "$new_image" ] && [ "$old_tag" != "${new_image##*:}" ]; then
  say "ERPNext site upgrade ${old_tag:-none} -> $new_image"
  echo "$new" >"$state/unverified"
  switch "$new" || say "the switch reported errors"
  wait_site_upgrade "$switched_at" || fail "site upgrade to $new_image FAILED. No rollback (database migrated): check kubectl -n $NS get pods,frappesite,jobs"
  sleep 30
  verify_site "$before" || fail "$new_image is deployed but the site is not healthy on it"
  rm -f "$state/unverified"
elif ! switch "$new" || ! wait_healthy "$before"; then
  say "rolling back to $current"
  nix-env -p /nix/var/nix/profiles/system --set "$current"
  switch "$current" || say "rollback switch reported errors, check the server"
  fail "$tag rolled back"
fi

echo "$rev" >"$state/deployed"
rm -f "$state/failed" "$state/failed.log"
say "deployed $tag ($rev)"

booted=$(readlink /run/booted-system/{initrd,kernel,kernel-modules} || true)
built=$(readlink /run/current-system/{initrd,kernel,kernel-modules} || true)
if [ "$REBOOT" = 1 ] && [ "$booted" != "$built" ]; then
  say "kernel changed, rebooting"
  erpnext-ping deploy ok <"$log"
  systemctl reboot
  exit 0
fi
erpnext-ping deploy ok <"$log"
