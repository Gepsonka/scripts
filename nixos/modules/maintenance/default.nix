# Keeping the box in line with git and telling you when it is not well (settings.gitops, settings.alerting):
#   erpnext-gitops    deploys the newest release tag, health-checked rollback         (gitops.sh)
#   erpnext-watchdog  health check every 5 minutes                                    (watchdog.sh, health.sh)
# Both report to healthchecks.io, which sends the emails: a service is down, the server stopped reporting
# (offline), a deploy failed. The Cloudflare tunnel status alert is separate (Cloudflare Notifications).
{
  config,
  lib,
  pkgs,
  settings,
  ...
}:
let
  g = settings.gitops;

  ping = pkgs.writeShellApplication {
    name = "erpnext-ping";
    runtimeInputs = with pkgs; [
      coreutils
      curl
    ];
    runtimeEnv = {
      PING_URL = settings.alerting.pingUrl;
      PING_KEY_FILE = config.sops.secrets.healthchecks-ping-key.path;
      PREFIX = settings.hostName;
    };
    text = builtins.readFile ./ping.sh;
  };

  health = pkgs.writeShellApplication {
    name = "erpnext-health";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gawk
      jq
      kubectl
      systemd
      config.services.tailscale.package
    ];
    runtimeEnv = {
      KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      REQUIRED_UNITS = lib.concatStringsSep " " [
        "k3s.service"
        "erpnext-bootstrap.service"
        "cloudflared-tunnel.service"
        "tailscaled.service"
        (if config.services.openssh.startWhenNeeded then "sshd.socket" else "sshd.service")
      ];
      NS_SITE = "frappe-prod";
      SITE_NAME = settings.erpnext.siteName;
      TRAEFIK_IP = settings.network.traefikClusterIP;
      DISK_LIMIT = "85";
    };
    text = builtins.readFile ./health.sh;
  };

  watchdog = pkgs.writeShellApplication {
    name = "erpnext-watchdog";
    runtimeInputs = [
      health
      ping
      pkgs.coreutils
      pkgs.systemd
    ];
    text = builtins.readFile ./watchdog.sh;
  };

  gitops = pkgs.writeShellApplication {
    name = "erpnext-gitops";
    runtimeInputs = [
      health
      ping
      config.nix.package
      pkgs.coreutils
      pkgs.curl
      pkgs.gawk
      pkgs.gitMinimal
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
      pkgs.kubectl
      pkgs.systemd
      pkgs.util-linux
    ];
    runtimeEnv = {
      KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
      REPO = g.repo;
      BRANCH = g.branch;
      TAG_PATTERN = g.tagPattern;
      DIR = g.dir;
      HOST_NAME = settings.hostName;
      NS = "frappe-prod";
      SITE = "prod-site";
      HEALTH_TIMEOUT = "1200";
      REBOOT = if g.allowReboot then "1" else "0";
    };
    text = builtins.readFile ./gitops.sh;
  };
in
{
  # `erpnext-health` by hand shows what the watchdog sees, `erpnext-gitops` deploys the newest release now
  environment.systemPackages = [
    health
    gitops
  ];

  systemd.services.erpnext-watchdog = {
    description = "ERPNext health check, reports to healthchecks.io";
    # a switch must not interrupt a run
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe watchdog;
      StateDirectory = "erpnext-watchdog";
      TimeoutStartSec = "4min";
    };
  };
  systemd.timers.erpnext-watchdog = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # let k3s and the pods come up after a boot before judging
      OnBootSec = "15min";
      OnUnitActiveSec = "5min";
      AccuracySec = "30s";
    };
  };

  systemd.services.erpnext-gitops = lib.mkIf g.enable {
    description = "Deploy the newest ${g.tagPattern} release tag of github.com/${g.repo} (${g.branch})";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    # it switches the system itself: a restart in the middle would kill it
    restartIfChanged = false;
    environment.HOME = "/root";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe gitops;
      StateDirectory = "erpnext-gitops";
      # build + bench re-init + site upgrade + health wait
      TimeoutStartSec = "2h";
    };
  };
  systemd.timers.erpnext-gitops = lib.mkIf g.enable {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # after a boot, let k3s and the site come up first
      OnBootSec = "10min";
      OnUnitInactiveSec = g.interval;
      AccuracySec = "30s";
    };
  };
}
