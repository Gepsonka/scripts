{
  lib,
  pkgs,
  settings,
  ...
}:
let
  # runc < 1.4.4 lets a malicious image bind-mount a host directory into a container
  # (GHSA-g2c3-j8g3-7gpw). nixos-26.05 still ships 1.4.3: swap it into the k3s runtime deps only
  # (just the final k3s wrapper rebuilds). The override turns itself off once nixpkgs catches up.
  runcFixed = pkgs.runc.overrideAttrs (_: {
    version = "1.4.4";
    src = pkgs.fetchFromGitHub {
      owner = "opencontainers";
      repo = "runc";
      tag = "v1.4.4";
      hash = "sha256-vHjUh+8BY7HwoeCCjGz7R6jf/sVKSxHUUPRoCaqY5s4=";
    };
  });
  k3sPackage =
    if lib.versionOlder pkgs.runc.version "1.4.4" then
      pkgs.k3s.overrideAttrs (old: {
        k3sRuntimeDeps = map (p: if (p.pname or "") == "runc" then runcFixed else p) old.k3sRuntimeDeps;
      })
    else
      pkgs.k3s;
in
{
  services.k3s = {
    enable = true;
    role = "server";
    package = k3sPackage;

    # servicelb is what would bind host ports 80/443. Traefik stays as the ingress controller
    # (built into k3s) but is exposed only as a ClusterIP, see the HelmChartConfig below.
    disable = [ "servicelb" ];

    extraFlags = [
      "--secrets-encryption" # encrypt Secret objects at rest in the datastore
      "--write-kubeconfig-mode=0600"
    ];

    manifests.traefik-config.content = {
      apiVersion = "helm.cattle.io/v1";
      kind = "HelmChartConfig";
      metadata = {
        name = "traefik";
        namespace = "kube-system";
      };
      spec.valuesContent = builtins.toJSON {
        # The k3s-bundled Traefik (rancher mirror) lags upstream security releases; 3.7.20 fixes
        # GHSA-3rh5-223h-cpwr, GHSA-x5pf-cqh3-2gv8, GHSA-cp28-5662-543f and others. Remove this pin
        # once k3s ships >= 3.7.20 itself.
        image = {
          registry = "docker.io";
          repository = "library/traefik";
          tag = "v3.7.20";
        };
        service.spec = {
          # chart v40+ reads the Service type from service.spec (a top-level service.type is ignored)
          type = "ClusterIP";
          clusterIP = settings.network.traefikClusterIP;
        };
        additionalArguments = [
          # TLS ends at Cloudflare. Keep X-Forwarded-Proto/For from cloudflared so Frappe sees https.
          # Safe: only the local cloudflared and in-cluster pods can reach this ClusterIP.
          "--entryPoints.web.forwardedHeaders.insecure=true"
        ];
      };
    };
  };

  environment.variables.KUBECONFIG = "/etc/rancher/k3s/k3s.yaml";
}
