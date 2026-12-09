# Fail the build early (and loudly) instead of deploying a half-configured, possibly exposed machine.
{ lib, settings, ... }:
let
  leaves = lib.collect (v: !(lib.isAttrs v)) settings;
  unset = lib.filter (v: lib.isString v && lib.hasInfix "CHANGEME" v) leaves;

  pubFiles = [
    "admin.pub"
    "host.pub"
  ];
  pubUnset = lib.filter (
    f: lib.hasInfix "CHANGEME" (builtins.readFile (../secrets + "/${f}"))
  ) pubFiles;

  # top-level keys of the sops file (plain text, only the values are encrypted)
  secretsFile = ../secrets/secrets.yaml;
  sopsText = if builtins.pathExists secretsFile then builtins.readFile secretsFile else "";
  missing = lib.filter (n: !lib.hasInfix "\n${n}: ENC[" "\n${sopsText}") (import ./secret-names.nix);
in
{
  assertions = [
    {
      assertion = unset == [ ];
      message = "settings.nix still contains CHANGEME placeholders. Fill in every CHANGEME value.";
    }
    {
      assertion = pubUnset == [ ];
      message = "secrets/{${lib.concatStringsSep "," pubUnset}} still hold the CHANGEME placeholder. Run scripts/init.sh.";
    }
    {
      assertion = missing == [ ];
      message = "secrets/secrets.yaml lacks: ${lib.concatStringsSep ", " missing}. Run scripts/init.sh (or `sops secrets/secrets.yaml`), then `git add secrets` (flakes ignore untracked files).";
    }
  ];
}
