# ERPNext server (NixOS)

This folder is a self-contained flake inside the `scripts` repo (the app and image build live one level up).
Every path and command below is relative to this folder: `cd nixos` first. `install-root/` (the decryption key,
the ISO) is gitignored: keep it here, never commit it.

On-prem **ERPNext (frappe-operator) on k3s on NixOS**, mirror of the live `frappe-prod` deployment.

## What you get

- **No open ports, except one you opted into.** Firewall is default-deny, k3s `servicelb` is off, Traefik is a ClusterIP (no host ports, no NodePorts). The single exception is **TCP 22 from the local network, key-only** (see below), switchable with `localSsh.enable` in `settings.nix`. With it off, `sshd` listens on `127.0.0.1` only.
- **Web only through Cloudflare: tunnel (outbound only) + Zero Trust Access.** The ERP origin also rejects any request without a valid Cloudflare Access JWT. No SSH goes through Cloudflare.
- **From outside: Tailscale SSH.** No open port, no VPN server: tailscaled serves SSH on the Tailscale IP, and the tailnet policy decides who gets in. Tailscale does not touch the firewall, which opens nothing on `tailscale0`, so the ERP web and k3s are never reachable over the tailnet.
- **USB closed.** Kernel `nousb`, devices never authorized, every USB/Thunderbolt/FireWire/Bluetooth driver blacklisted and un-loadable, udev deauthorizes stragglers.
- **Everything in git, deployed by GitOps on release tags.** The server deploys the newest `release-*` tag on `master` (checked every 5 min), health-checked, rolled back on failure. Untagged commits never reach prod. No push access to the server is needed or used.
- **Secrets with sops-nix.** One encrypted `secrets/secrets.yaml` in git, decrypted at activation with one key, never in the nix store.
- **Self-assembling.** After install, first boot creates the secrets, operator, MariaDB, bench, site and backups on its own.
- **Autoinstall ISO.** Boot the stick, walk away: it picks the disk, wipes it, installs offline and reboots.
- **Weekly OS update** (Sunday): CI commits the newest nixpkgs of the release (security fixes, kernel, k3s) and tags a release.
- **New ERPNext builds deploy themselves.** Every master image build commits its `build-NNN` to `image.json` and tags a release; the server rolls it out: bench re-init, migrate, cache clear, asset check.
- **Email alerts** when a service goes down, the server goes offline, or an update or deploy fails.

```
Browser --> Cloudflare (Access login) --> tunnel (outbound from the box) --> Traefik ClusterIP 10.43.0.80 --> ERPNext

LAN      --> TCP 22, sshd (private source addresses only; key-only)
Outside  --> Tailscale (outbound from the box) --> Tailscale SSH (tailnet login + policy)
```

## Layout

| Path | Purpose |
|---|---|
| `settings.nix` | All non-secret, site-specific values. `CHANGEME` blocks the build. |
| `image.json` | the ERPNext image the server runs (CI bumps it after every master image build) |
| `.sops.yaml`, `secrets/` | sops recipients, public keys, the encrypted `secrets/secrets.yaml` |
| `modules/hardening.nix` | USB, firewall, sysctl |
| `modules/ssh.nix` | key-only accounts, sshd (loopback by default) |
| `modules/local-ssh.nix` | SSH from the local network (port 22) |
| `modules/cloudflared.nix` | tunnel unit + Access enforcement at the origin |
| `modules/tailscale.nix` | tailnet join (auth key), Tailscale SSH for access from outside |
| `modules/k3s.nix` | k3s, Traefik as ClusterIP |
| `modules/erpnext/` | operator, MariaDB, bench/site CRs, R2 backups, bootstrap service |
| `modules/maintenance/` | GitOps deploys (`gitops.sh`), health watchdog, healthchecks.io alerts |
| `scripts/init.sh` | generate the decryption key, write `.sops.yaml`, encrypt all secrets |
| `hosts/installer/` | autoinstall ISO (boots, wipes the disk, installs offline, reboots) |
| `scripts/build-iso.sh` | build the autoinstall ISO |
| `scripts/install.sh` | alternative: install over ssh (nixos-anywhere + disko) |

## SSH from the local network

Controlled by `localSsh` in `settings.nix` (on by default). Gates, all three apply:

- **Interface:** `interface = null` (default) opens port 22 on every interface. `"en+"` limits it to wired ethernet.
- **Source:** only the networks in `allowedCidrs`. Default: every private range (`10/8`, `172.16/12`, `192.168/16`, `fd00::/8`), plus IPv6 link-local if `linkLocalIPv6 = true`. Connections from public internet addresses are dropped, even if the router forwards port 22. Narrow it to your LAN, e.g. `[ "192.168.1.0/24" ]`.
- **Auth:** ssh key only, 3 tries, no root, only the admin user. The keys are the lines of `secrets/admin.pub` (any type: ed25519, rsa, ecdsa, security keys).

Connect:

```bash
# The server's LAN address (DHCP from your router)
ssh admin@<server-lan-ip>

# Laptop cabled straight to the server, no IP setup (IPv6 link-local)
ping -6 ff02::1%<your-nic>            # find the server's fe80:: address
ssh admin@fe80::<server>%<your-nic>

# Laptop cabled straight to the server, fixed IPs: set localSsh.static, give the laptop 192.168.77.2/24
ssh admin@192.168.77.1
```

The server side must be a built-in NIC. USB ethernet adapters will not work on it because USB is disabled.

## SSH from outside: Tailscale SSH

The box joins your tailnet on first boot (auth key `tailscale-authkey` in `secrets/secrets.yaml`) as `erpnext`, with Tailscale SSH on. Logins are decided by the **tailnet policy**, not by `secrets/admin.pub`. Add an `ssh` rule in the Tailscale admin console (Access controls), e.g. with the auth key tagged `tag:erpnext`:

```jsonc
"tagOwners": { "tag:erpnext": ["autogroup:admin"] },
"ssh": [
  {
    "action": "check",                          // browser re-login every 12h; "accept" = no re-check
    "src":    ["<botond's tailnet login>", "<beni's tailnet login>"],
    "dst":    ["tag:erpnext"],
    "users":  ["admin"]                         // log in as admin (passwordless sudo), never root
  }
]
```

With the default "allow all" access rules nothing else is needed. With restricted rules, also grant the same users `tcp:22` on `tag:erpnext`.

Connect from anywhere on the tailnet:

```bash
tailscale ssh admin@erpnext        # or plain: ssh admin@erpnext (MagicDNS name)
```

## 1. One-time Cloudflare setup (cannot be declared in Nix)

```bash
nix develop
cloudflared tunnel login
cloudflared tunnel create erpnext                      # prints the tunnel UUID, writes ~/.cloudflared/<uuid>.json
cloudflared tunnel route dns erpnext erp.d-trend.com   # at cutover time, see note below
```

In **Zero Trust > Access > Applications** create a *self-hosted* app for the ERP hostname with an allow policy (your IdP or emails), and copy its **AUD tag** into `settings.nix` (`cloudflare.erpAccessAudTag`).

Set `cloudflare.accessTeamName` (your `<team>.cloudflareaccess.com` prefix) and `cloudflare.tunnelId`.

**Cutover note:** `erp.d-trend.com` currently points at the Hetzner box. `route dns` refuses to overwrite it. Switch the record only when you are ready to move traffic.

## 2. Secrets

```bash
nix develop
scripts/init.sh --cf-creds ~/.cloudflared/<uuid>.json
```

This creates **the decryption key** at `install-root/etc/ssh/ssh_host_ed25519_key` (gitignored). **Back it up.** It is also sshd's host key. It writes `.sops.yaml` (recipients) and `secrets/secrets.yaml`. Then fill remaining `CHANGEME`s in `settings.nix` and `git add -A`.

`secrets/admin.pub` holds your ssh public keys, one per line. Put them there before running `init.sh` (or pass a single one with `--admin-key`). Only the ed25519 keys can also decrypt secrets.

| Secret | Note |
|---|---|
| `encryption-key` | Paste the **live** Frappe `encryption_key` to restore existing data, otherwise stored passwords in a restored DB are unreadable |
| `admin-password` | ERPNext `Administrator` login |
| `r2-*` | Cloudflare R2 backup credentials |
| `tailscale-authkey` | Tailscale admin console > Settings > Keys: **pre-approved**, ideally **tagged** (tagged devices do not expire). One-time use is enough, it is only needed for the first join |
| `healthchecks-ping-key` | empty = no email alerts (see [Deploys, updates and alerts](#deploys-updates-and-alerts)) |
| `mysql-root-password`, `site-db-password` | generated for you |

Edit later (from this folder): `sops secrets/secrets.yaml`, commit, push, release (Actions > Release): the server picks it up and restarts what uses the secret. sops reads your key from `~/.ssh/id_ed25519`; for a key elsewhere set `SOPS_AGE_SSH_PRIVATE_KEY_CMD="cat /path/to/key"` (a key that lives only in an ssh agent cannot decrypt). Add or remove an admin: edit the `keys` in `.sops.yaml` (and `secrets/admin.pub`), then `sops updatekeys secrets/secrets.yaml`.

## 3. Install

### Option A: autoinstall ISO

```bash
nix develop
scripts/build-iso.sh                      # -> erpnext-autoinstall.iso
sudo dd if=erpnext-autoinstall.iso of=/dev/sdX bs=4M conv=fsync status=progress
```

Boot the target from the stick in **UEFI** mode (USB boot is fine, only the *installed* system disables USB). The default menu entry:

1. picks the disk: `settings.disk = "auto"` takes the only internal, non-USB disk of 16 GiB or more. With several it lists them and asks. A fixed `/dev/disk/by-id/...` path skips the question.
2. shows the disk and counts down **15 s. Any key aborts**, nothing is written.
3. wipes the disk, installs the system from the stick (no network needed), reboots. Remove the stick.

If the stick boots again after a finished install, it sees the existing install and asks you to type `WIPE` instead of erasing it. The second menu entry, *rescue shell (no install)*, boots the same live system without installing. Watch an install remotely: `ssh root@<installer-ip>` (your `admin.pub` keys), `journalctl -ft erpnext-autoinstall`.

**The ISO contains the decryption key.** Anyone with the image or the stick can decrypt every secret. Keep it like the key, wipe the stick after the install.

The ISO uses the generic `hosts/erpnext/hardware-configuration.nix`. To tune it later, run `nixos-generate-config --show-hardware-config` on the box and commit the result.

### Option B: over ssh (nixos-anywhere)

Needs a fixed `settings.disk` path. Boot the target from any NixOS installer (USB is fine, only the *installed* system disables USB) with root ssh, then:

```bash
scripts/install.sh --key install-root/etc/ssh/ssh_host_ed25519_key root@<installer-ip>
```

That key is the only secret you provide. The script refuses a key that does not match `secrets/host.pub`.

First boot (watch over LAN ssh or `tailscale ssh admin@erpnext`): `journalctl -fu erpnext-bootstrap`, then `kubectl -n frappe-prod get pods,frappesite`.

Commit the generated `hosts/erpnext/hardware-configuration.nix`.

## 4. Verify the claims

```bash
# from another machine on the LAN: only 22/tcp may answer (or nothing if localSsh.enable = false)
nmap -Pn -p- <server-ip>; sudo nmap -Pn -sU --top-ports 200 <server-ip>   # UDP must be all filtered
# from the internet (public source address), 22 must be filtered too
# over the tailnet: only Tailscale SSH answers, nothing else
nmap -Pn -p- erpnext

# on the server
sudo iptables -S nixos-fw | head          # only established/related + trusted pod interfaces
ls /sys/bus/usb/devices                    # empty or missing
sudo modprobe usb_storage                  # must fail
sudo systemctl status cloudflared-tunnel tailscaled erpnext-bootstrap
```

`ss -tlnp` will still show k3s sockets on `0.0.0.0` (API 6443, kubelet 10250). They are internal and dropped by the firewall from every external interface. The only accept rules are loopback, the two pod interfaces, and the stock DHCP client replies (v4, plus DHCPv6 on link-local only).

## 5. Day 2

- **Deploy changes:** merge to `master`, then release it: Actions > **Release** > Run workflow (or push a `release-YYYYMMDD-HHMMSS` tag). The server deploys within ~5 minutes, see [GitOps](#gitops). Do not `nixos-rebuild --target-host` or `kubectl patch` by hand: the next release replaces it.
- **New ERPNext image:** automatic, see [New ERPNext builds](#new-erpnext-builds).
- **Check for a new release now / see what happened:** `sudo systemctl start erpnext-gitops`, `journalctl -u erpnext-gitops`.
- **Logs:** `kubectl -n frappe-prod logs -l app=...`, `k9s`.
- **Restore data from R2:** this config creates an *empty* site. Use the operator's `SiteRestore` CR or `bench restore` with the backup from the bucket.

## Deploys, updates and alerts

### GitOps

The server follows `settings.gitops` (`Gepsonka/scripts`, tags `release-*` on branch `master`, folder `nixos`). The repo is public, so the server needs no credentials to read it, and nothing outside can reach the server: it pulls.

**What gets deployed is a release tag, never `master` itself.** A tag is `release-YYYYMMDD-HHMMSS` (UTC); the newest one wins, and it deploys everything on `master` up to its commit. Who tags:

| Change | Released by |
|---|---|
| app code merged to `master` | `docker-build.yml`: builds the image, commits `build-NNN` to `image.json`, tags that commit |
| weekly OS update | `nixos.yml`: commits the nixpkgs bump, tags it |
| anything else (`nixos/` config, secrets, a pinned image) | you: Actions > **Release** > Run workflow, or `git tag -a release-$(date -u +%Y%m%d-%H%M%S) -m "why" origin/master && git push origin --tags` |

Tags made by CI also release any untagged commits before them. A tag whose commit is not on `master` is refused (reported as a failed deploy).

`erpnext-gitops.timer` (every 5 min, from 10 min after boot):

1. asks GitHub for the newest release tag. Already deployed (or already failed, see below): nothing to do. Not on `master`: refused
2. builds this host's system from the tagged commit. If it is the running system (nothing in `nixos/` changed), it is marked deployed
3. switches. `erpnext-bootstrap` re-applies the Kubernetes objects (operator, MariaDB, bench, site, backups, secrets)
4. **ERPNext image unchanged:** waits up to 20 min until there is **no new health problem** (see below), otherwise **rolls back** to the previous system
5. **ERPNext image changed:** waits for the site upgrade job, then checks that the site answers and every stylesheet and script of `/login` loads. **No rollback**: the database is already migrated for the new image
6. reboots only if the kernel changed (`gitops.allowReboot`)
7. reports to healthchecks (`erpnext-deploy`): ok on every run, fail with the log

A failed release is not retried (the failure is reported every round); the next tag is. A failed image deploy turns ok on its own once the site is healthy on it.

### New ERPNext builds

`image.json` names the image. On every master push that touches the app, `../.github/workflows/docker-build.yml` builds `brotond/erpnext-scripts-operator:build-NNN`, then its `deploy` job commits `build-NNN` to `image.json` (never moving it backwards) and tags that commit as a release. The server deploys it:

1. `FrappeBench/prod-bench` gets the new tag: the operator re-inits the bench (asset sync) and rolls the pods
2. once the bench runs it, `FrappeSite/prod-site` gets `frappe.io/site-version: build-NNN`: the operator re-runs the site init as an upgrade (`bench migrate`, cache clear)

Both come from the one value in `image.json`, so a bench on a new image with an un-migrated site (stale asset hashes, every CSS file 404, the 2026-12-09 outage) cannot happen through this path.

- **Pin or roll forward/back:** edit `image.json`, commit, push, release (Actions > Release). Rolling back runs the *old* code against an already migrated database: only for builds you know are compatible.
- **Never** `kubectl patch` the bench or annotate the site by hand. The next deploy reverts it, and a half-done manual change is what caused the outage above.

### Weekly OS update

`../.github/workflows/nixos.yml`, Sunday 17:00 UTC (18:00 Budapest in winter): moves **only nixpkgs** to the newest commit of its release branch (`nixos-26.05`), builds the system, commits `flake.lock` to `master` and tags a release. The server deploys it like any release, with the health-checked rollback, and reboots if the kernel changed (a few minutes of downtime some Sundays). Run it now: Actions > NixOS server > Run workflow.

Not updated by it: the **NixOS release** itself. When the release reaches end-of-life its branch stops moving and the job fails saying so. Then move `flake.nix` to the next release.

The same workflow builds the system on every pull request and push that touches `nixos/`, so a config that does not build never reaches `master`.

### Health watchdog and email

`erpnext-health` (run it by hand any time) checks:

- **systemd:** k3s, erpnext-bootstrap, cloudflared, tailscaled, sshd running, no failed unit
- **Kubernetes:** node Ready, no memory/disk/PID pressure, every Deployment/StatefulSet fully ready
- **Backups:** the daily backup and R2 push jobs succeeded within 26 h
- **ERPNext:** answers `/api/method/ping` through Traefik (the path cloudflared uses)
- **Tailscale:** logged in
- **Disk:** `/` and `/boot` below 85 %

`erpnext-watchdog.timer` runs it every 5 minutes (from 15 min after boot) and reports to [healthchecks.io](https://healthchecks.io), which sends the emails. A problem has to show up twice in a row (5 min apart) before it alerts. healthchecks.io emails you when:

- a check fails (`down`, with the list of problems) and when it recovers (`up`)
- the server stops reporting at all (power, network, crash)
- a deploy fails or rolls back (OS update and new ERPNext builds included)

Setup (free account):

1. Sign up at healthchecks.io with the address that should get the alerts (email notifications are on by default).
2. In the project, create two checks named exactly:
   - `erpnext-health`: **Simple**, period **5 minutes**, grace **20 minutes**
   - `erpnext-deploy`: **Simple**, period **5 minutes**, grace **2 hours** (a deploy with an image change can take ~45 min)
   (If you skip this, the server creates them on first ping, but with a 1-day period: an offline server would be noticed a day late.)
3. Project **Settings > API Access > Create ping key**, put it in `healthchecks-ping-key` (`sops secrets/secrets.yaml`), commit, push.

With the key empty the server sends no alerts of its own.

**Second channel, Cloudflare:** a *Tunnel Health Alert* notification (Cloudflare dashboard > Notifications) emails when tunnel `erpnext-onprem` goes down, degraded, or healthy again. It needs nothing on the server.

## Known limits and trade-offs

- **Lockout is real.** No USB means LAN ssh (your ssh key) and Tailscale SSH (your tailnet login) are the only doors. If both break, you recover by reinstalling from an installer. Set a BIOS/UEFI password, because kernel-level blocking does not cover firmware. Leave USB boot enabled only while you install from the stick.
- **LAN SSH is a real inbound port.** It is key-only (no passwords exist) and only accepts private source addresses, but anything on the LAN can knock on it. Narrow `allowedCidrs` to your subnet, or set `localSsh.enable = false` to rely on Tailscale SSH alone.
- **Tailscale node key expiry.** Untagged machines drop off the tailnet after 180 days. Use a tagged auth key, or disable key expiry for `erpnext` in the admin console.
- **The autoinstall ISO is a secret.** It carries the decryption key. Copies also stay in the build machine's `/nix/store` until garbage-collected (`build-iso.sh` prints how).
- **`sudo` has no password** (there are no passwords at all). Protection is your ssh key on the LAN, your tailnet login from outside.
- **No disk encryption.** Unattended on-prem boot needs a key on the box anyway (TPM or remote unlock is a possible next step).
- **Operator pins:** `frappe-operator v4.1.2`, MariaDB `10.11`, ERPNext image from `image.json`. Images are pulled from Docker Hub and ghcr.io on first boot, so the box needs outbound internet.
- **R2 push job** runs `pip3 install boto3` on every run (same as live).
- **Deploy rollback covers a running system, not a kernel that does not boot.** If a new kernel fails to boot, pick the previous generation in the boot menu (5 s at power-on, needs a screen and keyboard; the menu runs before Linux, so a USB keyboard works there).
