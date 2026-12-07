#!/bin/bash
# Vendored from vyogotech/frappe-erpnext-images-for-operator (Apache-2.0)
# https://github.com/vyogotech/frappe-erpnext-images-for-operator
#
# Generic entrypoint expected by the frappe-operator: it maps an arbitrary
# runtime UID into /etc/passwd (OpenShift-style) when needed, then execs
# whatever command/args the operator configured for the container
# (gunicorn CMD, nginx-entrypoint.sh, "bench schedule", "bench worker ...").
set -e

# if the running uid is not in /etc/passwd, create it
# This is required for OpenShift compatibility
if ! whoami &> /dev/null; then
  if [ -w /etc/passwd ]; then
    echo "Mapping arbitrary UID $(id -u) to frappe user in /etc/passwd"
    echo "${USER_NAME:-frappe}:x:$(id -u):0:${USER_NAME:-frappe} user:${HOME}:/sbin/nologin" >> /etc/passwd
  else
    echo "Warning: /etc/passwd is not writable. Cannot map UID $(id -u)."
  fi
fi

echo "Current User: $(id -u), Group: $(id -g)"
echo "Home Directory: ${HOME}"

# --- socketio: authenticate users against the in-cluster backend ----------
# frappe's realtime server calls back to the site (get_user_info) to
# authenticate each socket. Without webserver_host/webserver_port in
# common_site_config.json it uses the browser's Origin, i.e. the public URL.
# From inside the cluster that goes out through the edge proxy (Cloudflare
# Access) and comes back as an HTML login page, so every connection fails with
# "Unauthorized: SyntaxError: Unexpected token '<'".
#
# The operator regenerates common_site_config.json from a fixed template on
# every bench init and has no spec field for extra keys, so set the two keys
# here, only for the socketio component. The backend defaults to the bench's
# gunicorn service (<bench>-gunicorn:8000), derived from the pod name
# (<bench>-socketio-<hash>-<id>); override with SOCKETIO_BACKEND_HOST/PORT.
# Never blocks startup: any problem only logs a warning.
configure_socketio_backend() {
  local cfg="${COMMON_SITE_CONFIG:-/home/frappe/frappe-bench/sites/common_site_config.json}"
  local host="${SOCKETIO_BACKEND_HOST:-}"
  local port="${SOCKETIO_BACKEND_PORT:-8000}"

  if [ -z "$host" ]; then
    case "${HOSTNAME:-}" in
      *-socketio-*) host="${HOSTNAME%%-socketio-*}-gunicorn" ;;
      *)
        echo "Warning: cannot derive backend host from HOSTNAME='${HOSTNAME:-}'; set SOCKETIO_BACKEND_HOST. Realtime auth may fail." >&2
        return 0
        ;;
    esac
  fi

  if [ ! -f "$cfg" ] || ! command -v jq >/dev/null 2>&1; then
    echo "Warning: $cfg or jq missing; skipping socketio backend config." >&2
    return 0
  fi

  # Respect an explicit setting already present in the config.
  if jq -e '.webserver_host and .webserver_port' "$cfg" >/dev/null 2>&1; then
    echo "socketio: webserver_host/port already set in $(basename "$cfg"); leaving as is."
    return 0
  fi

  local tmp
  tmp="$(mktemp "${cfg}.XXXXXX")" || { echo "Warning: cannot create temp file next to $cfg" >&2; return 0; }
  if jq --arg h "$host" --argjson p "$port" '. + {webserver_host: $h, webserver_port: $p}' "$cfg" >"$tmp"; then
    # mktemp creates 0600; keep the original mode (GNU chmod), else 0644.
    chmod --reference="$cfg" "$tmp" 2>/dev/null || chmod 644 "$tmp"
    mv -f "$tmp" "$cfg" && echo "socketio: backend for realtime auth set to ${host}:${port}"
  else
    rm -f "$tmp"
    echo "Warning: failed to update $cfg; realtime auth may fail." >&2
  fi
  return 0
}

case "$*" in
  *socketio.js*) configure_socketio_backend ;;
esac

exec "$@"
