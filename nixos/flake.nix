{
  description = "On-prem ERPNext on NixOS + k3s. No open ports, Cloudflare-tunnel-only access, sops secrets, GitOps.";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      sops-nix,
      disko,
      ...
    }:
    let
      system = "x86_64-linux";
      settings = import ./settings.nix;
      pkgs = nixpkgs.legacyPackages.${system};

      # The sops decryption key (= ssh host key), read from outside the repo (it is gitignored), so this needs --impure.
      hostKey =
        let
          path = builtins.getEnv "ERPNEXT_HOST_KEY";
        in
        if path == "" then
          throw "set ERPNEXT_HOST_KEY to the decryption key and build with --impure (scripts/build-iso.sh does both)"
        else
          builtins.path {
            inherit path;
            name = "erpnext-host-key";
          };
    in
    {
      nixosConfigurations.${settings.hostName} = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit settings; };
        modules = [
          disko.nixosModules.disko
          sops-nix.nixosModules.sops
          ./hosts/erpnext
        ];
      };

      # Autoinstall ISO for the system above. Contains the decryption key: build with scripts/build-iso.sh.
      nixosConfigurations.installer = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = {
          inherit settings hostKey;
          target = self.nixosConfigurations.${settings.hostName};
        };
        modules = [ ./hosts/installer ];
      };

      packages.${system}.iso = self.nixosConfigurations.installer.config.system.build.isoImage;

      # `nix develop` gives you sops, ssh-to-age and cloudflared for the setup steps in README.md
      devShells.${system}.default = pkgs.mkShell {
        packages = [
          pkgs.sops
          pkgs.ssh-to-age
          pkgs.cloudflared
          pkgs.age
          pkgs.openssh
          pkgs.jq
        ];
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
