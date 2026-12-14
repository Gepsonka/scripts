# Dev copy of prod

Runs the ERPNext of this checkout on a dev machine's k3s the same way prod runs it: the same
frappe-operator, MariaDB, bench and site settings ([`nixos/modules/erpnext`](../nixos/modules/erpnext)),
loaded with a fresh copy of prod's data. Use it to try a change, and the migration a release will run,
before it reaches prod.

| Script | What it does |
| --- | --- |
| `dev/up.sh` | Builds the image from the checkout (podman, same Dockerfiles as CI), imports it into k3s and deploys or upgrades the dev site. Re-run after every change. |
| `dev/restore-prod.sh` | Replaces the dev site's data with a fresh prod backup, mutes it, then runs `bench migrate` with the dev image. |
| `dev/down.sh` | Removes the dev site, its database and files. |

A typical round: check out the branch, `dev/up.sh`, `dev/restore-prod.sh`, test, and repeat `dev/up.sh`
after each commit (it migrates the data already loaded; run `restore-prod.sh` again for a clean copy).

## Requirements

On the dev machine: k3s with the frappe-operator (v4.1.2, as on prod) installed, podman, Tailscale on
the same tailnet as prod (for Tailscale SSH to `admin@erpnext`, prod's SSH policy must allow it), and
`jq`, `envsubst`, `openssl`, `sudo`. The first build takes about 20 minutes, later ones reuse the cache.

## Access

The site is reachable only from the tailnet: `up.sh` publishes it with `tailscale serve` at
`http://<this machine's tailnet name>:8080` (it prints the URL). Plain HTTP is fine there, since the
tailnet encrypts the traffic. Ports 80/443 don't work: k3s's Traefik load balancer takes them on every
address of the box. There is deliberately no ingress, since a dev box may have a public IP and Traefik
would serve the site on it.

Log in with your prod user and password, or as Administrator with the dev password:

```bash
. dev/env.sh && secret_value frappe-dev dev-site-admin-password password
```

## What is different from prod

- The copy can't reach anyone: emails are muted, the scheduler is paused, and every Email Account and
  Webhook is disabled. The dev site has its own encryption key, so passwords stored in prod settings
  (mail accounts, integrations) don't decrypt.
- Secrets are generated on the first `up.sh` and stay in the dev k3s only.
- No nightly backups and no R2 upload.
- QZ Tray printing still runs in your browser: printing from the dev site prints on your real printer.

Settings (namespaces, prod's SSH target, the site name) are in [`env.sh`](env.sh); each can be
overridden from the environment.
