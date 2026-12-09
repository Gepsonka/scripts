# sops-nix: every secret lives in secrets/secrets.yaml, committed encrypted (recipients: ../.sops.yaml) and
# decrypted on the machine at activation with ONE private key: the ssh host key at
# /etc/ssh/ssh_host_ed25519_key. That key is the only thing you supply at install time.
# Decrypted files land in /run/secrets (tmpfs, root-only, never in the nix store or on disk).
{ lib, ... }:
let
  # units restarted when their secret changes (the erpnext bootstrap re-creates the Kubernetes Secrets)
  restartUnits = {
    cloudflared-credentials = [ "cloudflared-tunnel.service" ];
    mysql-root-password = [ "erpnext-bootstrap.service" ];
    site-db-password = [ "erpnext-bootstrap.service" ];
    admin-password = [ "erpnext-bootstrap.service" ];
    encryption-key = [ "erpnext-bootstrap.service" ];
    r2-access-key-id = [ "erpnext-bootstrap.service" ];
    r2-secret-access-key = [ "erpnext-bootstrap.service" ];
  };
in
{
  sops = {
    defaultSopsFile = ../secrets/secrets.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    gnupg.sshKeyPaths = [ ];

    secrets = lib.genAttrs (import ./secret-names.nix) (name: {
      mode = "0400";
      owner = "root";
      group = "root";
      restartUnits = restartUnits.${name} or [ ];
    });
  };
}
