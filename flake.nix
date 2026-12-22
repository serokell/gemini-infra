{
  description = "NixOS systems for internal services";

  nixConfig = {
    flake-registry = "https://github.com/serokell/flake-registry/raw/master/flake-registry.json";
  };

  inputs = {
    flake-compat.flake = false;
    stevenblack-hosts = {
      url = "github:StevenBlack/hosts/3.7.1";
      flake = false;
    };
    composition-c4.url = "github:fossar/composition-c4";
    subspace.url = "github:serokell/subspace";
    # Subspace still uses buildGoPackage, which was removed from nixpkgs.
    subspace.inputs.nixpkgs.follows = "nixpkgs-subspace";

    tzbot.url = "github:serokell/tzbot";
    tzbot.inputs.serokell-nix.follows = "serokell-nix";

    serokell-nix.url = "github:serokell/serokell.nix";
    serokell-nix.inputs.nixpkgs.follows = "nixpkgs";
    nixpkgs-ghc864 = {
      url = "github:NixOS/nixpkgs/34c7eb7545d155cc5b6f499b23a7cb1c96ab4d59";
      flake = false;
    };
    nixpkgs-subspace.url = "github:NixOS/nixpkgs/7f9b6e2babf232412682c09e57ed666d8f84ac2d";
    deploy-rs.inputs.nixpkgs.follows = "nixpkgs";
    vault-secrets.inputs.nixpkgs.follows = "nixpkgs";
    signal-provision.url = "git+ssh://git@github.com/serokell/signal-provision";

    terranix-simple = {
      url = "git+ssh://git@github.com/serokell/terranix-simple";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    terranix.url = "github:terranix/terranix";
    terranix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, serokell-nix, deploy-rs, flake-utils, vault-secrets
    , composition-c4, terranix, terranix-simple, ... }@inputs:
    let
      inherit (nixpkgs.lib) nixosSystem filterAttrs const recursiveUpdate;
      inherit (builtins) readDir mapAttrs attrNames;

      allOverlays = [
        serokell-nix.overlay
        vault-secrets.overlays.default
        composition-c4.overlays.default
        terranix-simple.overlay
      ];

      servers = mapAttrs (path: _: import (./servers + "/${path}"))
        (filterAttrs (_: t: t == "directory") (readDir ./servers));

      system = "x86_64-linux";
      # The pinned nixpkgs no longer supports Intel macOS.
      supportedSystems = builtins.filter (s: s != "x86_64-darwin") flake-utils.lib.defaultSystems;

      mkSystem = config:
        nixosSystem {
          inherit system;
          modules = [ config ./common.nix { nixpkgs.overlays = allOverlays; } ];
          specialArgs = {
            inputs = inputs;
            libPath = toString ./lib;
          };
        };

      # make a matrix to use in GitHub pipeline
      mkMatrix = name: attrs: {
        include = map (v: { ${name} = v; }) (attrNames attrs);
      };

    in {
      nixosConfigurations = mapAttrs (const mkSystem) servers;

      deploy = {
        magicRollback = true;
        autoRollback = true;
        sshOpts = [ "-p" "17788" ];
        nodes = mapAttrs (_: nixosConfig: {
          hostname =
            "${nixosConfig.config.networking.hostName}.${nixosConfig.config.networking.domain}";

          profiles.system.user = "root";
          profiles.system.path =
            deploy-rs.lib.${system}.activate.nixos nixosConfig;
        }) self.nixosConfigurations;
      };
    } // flake-utils.lib.eachSystem supportedSystems (system:
      let
        pkgsAllowUnfree = import nixpkgs {
          inherit system;
          config.allowUnfreePredicate = pkg: builtins.elem (pkg.pname) [ "terraform" "vault" ];
        };
        pkgs = serokell-nix.lib.pkgsWith pkgsAllowUnfree allOverlays;

        tfConfigAst = terranix.lib.terranixConfiguration {
          inherit system pkgs;
          modules = [
            terranix-simple.terranixModules
            ./terraform/main.nix
            ./terraform/alzirr.nix
            ./terraform/mebsuta.nix
            ./terraform/tejat-prior.nix
          ];
        };

        tf-lib = serokell-nix.lib.terraform { inherit pkgs tfConfigAst; };

      in {
        devShell = self.devShells.${system}.default;
        devShells.default = pkgs.mkShell {
          VAULT_ADDR = "https://vault.serokell.org:8200";
          SSH_OPTS = "${builtins.concatStringsSep " " self.deploy.sshOpts}";
          buildInputs = [
            deploy-rs.packages.${system}.deploy-rs
            pkgs.vault
            (pkgs.vault-push-approle-envs self)
            (pkgs.vault-push-approles self)
            pkgs.awscli
          ];
        };

        # used in GitHub pipeline
        server-matrix = mkMatrix "server" servers;
        check-matrix = mkMatrix "check" self.checks.${system};

        checks = deploy-rs.lib.${system}.deployChecks self.deploy // {
          trailing-whitespace = pkgs.build.checkTrailingWhitespace ./.;
          inherit (tf-lib) tf-validate;
        };

        apps = tf-lib.mkApps ["apply" "plan" "destroy"];
      });
}
