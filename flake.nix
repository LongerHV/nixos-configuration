{
  description = "My config";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixos-hardware.url = "github:NixOS/nixos-hardware/master";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    agenix = {
      url = "github:ryantm/agenix";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    neovim-plugins = {
      url = "github:LongerHV/neovim-plugins-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    xenon = {
      url = "github:LongerHV/xenon";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    kubectl = {
      url = "github:LongerHV/kubectl-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixgl = {
      url = "github:guibou/nixGL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    hermes-agent = {
      url = "github:NousResearch/hermes-agent/v0.23.6";
      # Pinned to hermes-agent's own lock: newer nixos-unstable ships patchelf 0.15.2,
      # which hermes' patchelfFixed patch (written for 0.19.2) does not apply to.
      # inputs.nixpkgs.url = "github:NixOS/nixpkgs/02c087f3fe673c9e317f206a627cb6b910336dbe";
    };
  };

  outputs =
    { self
    , nixpkgs
    , nixpkgs-unstable
    , nixos-hardware
    , home-manager
    , agenix
    , deploy-rs
    , neovim-plugins
    , xenon
    , kubectl
    , nixgl
    , ...
    }@inputs:
    let
      inherit (self) outputs;
      forAllSystems = nixpkgs.lib.genAttrs [ "aarch64-linux" "x86_64-linux" ];
      defaultOverlay = import ./overlay/default.nix;
      overlays = [
        neovim-plugins.overlays.default
        kubectl.overlays.default
        agenix.overlays.default
        nixgl.overlays.default
        (final: prev: {
          # Imported rather than legacyPackages so it inherits the host's
          # nixpkgs config (allowUnfree etc.).
          unstable = import nixpkgs-unstable {
            inherit (prev.stdenv.hostPlatform) system;
            inherit (prev) config;
          };
        })
        defaultOverlay
      ];
      nixosModules = import ./modules/nixos;
      homeManagerModules = (import ./modules/home-manager) // xenon.homeManagerModules;
      legacyPackages = forAllSystems (system:
        import inputs.nixpkgs {
          inherit system overlays;
          config.allowUnfree = true;
        }
      );
    in
    {
      inherit legacyPackages nixosModules homeManagerModules;
      overlays.default = defaultOverlay;

      devShells = forAllSystems (system: {
        default = legacyPackages.${system}.callPackage ./shell.nix { };
        node = legacyPackages.${system}.callPackage ./shells/node.nix { };
        go = legacyPackages.${system}.callPackage ./shells/go.nix { };
        python = legacyPackages.${system}.callPackage ./shells/python.nix { };
        pythonPoetry = legacyPackages.${system}.callPackage ./shells/pythonPoetry.nix { };
        pythonUV = legacyPackages.${system}.callPackage ./shells/pythonUV.nix { };
        pythonVenv = legacyPackages.${system}.callPackage ./shells/pythonVenv.nix { };
        lint = legacyPackages.${system}.callPackage ./shells/lint.nix { };
      });

      formatter = forAllSystems (system: nixpkgs.legacyPackages."${system}".nixpkgs-fmt);

      templates = import ./templates;

      nixosConfigurations =
        let
          defaultModules = (builtins.attrValues nixosModules) ++ [
            agenix.nixosModules.default
            home-manager.nixosModules.default
          ];
          specialArgs = { inherit inputs outputs overlays; };
          deployTarget = { mySystem.deployTarget = true; };
        in
        {
          mordor = nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              ./nixos/mordor
            ];
          };
          angmar = nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              inputs.disko.nixosModules.disko
              deployTarget
              ./nixos/angmar
            ];
          };
          nasgul = nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              deployTarget
              ./nixos/nasgul
            ];
          };
          playground = nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              ./nixos/playground
            ];
          };
          smaug = nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              deployTarget
              ./nixos/smaug
            ];
          };
          anarion = nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              deployTarget
              { networking.hostName = "anarion"; }
              ./nixos/anarion
            ];
          };
          isildur = nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              deployTarget
              { networking.hostName = "isildur"; }
              ./nixos/anarion
            ];
          };
          # palantir runs services.desktopManager.plasma6 for its plasma-bigscreen
          # HTPC session. nixpkgs (pinned nixos-26.05) doesn't ship plasma-bigscreen
          # at all, and a host-scoped overlay swapping just pkgs.kdePackages to
          # nixpkgs-unstable hits nixpkgs' kdePackages splicing internals (SDDM's
          # wrapper mixes cfg.package with pkgs.qt6.* directly, and pkgs.kdePackages
          # scope members cross-reference each other in ways that don't cleanly
          # resolve through a partial overlay) — confirmed via repeated failed
          # build attempts. Building this host's entire system against
          # nixpkgs-unstable instead avoids all of that: everything (kwin,
          # plasma-workspace, SDDM, qt6, ...) comes from one coherent evaluation.
          palantir = nixpkgs-unstable.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              inputs.disko.nixosModules.disko
              deployTarget
              ./nixos/palantir
            ];
          };
          sd-image = nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = defaultModules ++ [
              "${nixpkgs}/nixos/modules/installer/sd-card/sd-image-aarch64-installer.nix"
              { sdImage.compressImage = false; }
              ./nixos/sd-image
            ];
          };
          isoimage = nixpkgs.lib.nixosSystem {
            system = "x86_64-linux";
            inherit specialArgs;
            modules = defaultModules ++ [
              "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-graphical-gnome.nix"
              { isoImage.squashfsCompression = "gzip -Xcompression-level 1"; }
              ./nixos/iso
            ];
          };
          isoimage-server = nixpkgs.lib.nixosSystem {
            system = "x86_64-linux";
            inherit specialArgs;
            modules = defaultModules ++ [
              "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
              {
                isoImage.squashfsCompression = "gzip -Xcompression-level 1";
                mySystem.user = "nixos";
              }
            ];
          };
        };

      homeConfigurations = {
        # Ubuntu at work
        mmieszczak = home-manager.lib.homeManagerConfiguration {
          pkgs = legacyPackages.x86_64-linux;
          extraSpecialArgs = { inherit inputs outputs overlays; };
          modules = (builtins.attrValues homeManagerModules) ++ [
            ./home-manager/work.nix
          ];
        };
      };

      deploy.nodes =
        let
          mkDeployConfig = hostname: configuration: {
            inherit hostname;
            profiles.system =
              let
                inherit (configuration.config.nixpkgs.hostPlatform) system;
                # Use deploy-rs from nixpkgs (prebuilt in cache.nixos.org) instead of
                # building it from the flake input, which is slow on ARM targets.
                deployPkgs = import nixpkgs {
                  inherit system;
                  overlays = [
                    deploy-rs.overlays.default
                    (_: super: {
                      deploy-rs = {
                        inherit (nixpkgs.legacyPackages.${system}) deploy-rs;
                        inherit (super.deploy-rs) lib;
                      };
                    })
                  ];
                };
              in
              {
                path = deployPkgs.deploy-rs.lib.activate.nixos configuration;
                # Root login is restricted to Yubikey (sk-ssh-ed25519) keys, see mySystem.deployTarget
                sshUser = "root";
                user = "root";
              };
          };
        in
        {
          angmar = mkDeployConfig "angmar.lan" self.nixosConfigurations.angmar;
          nasgul = mkDeployConfig "nasgul.lan" self.nixosConfigurations.nasgul;
          smaug = mkDeployConfig "smaug.lan" self.nixosConfigurations.smaug;
          isildur = mkDeployConfig "isildur.lan" self.nixosConfigurations.isildur;
          anarion = mkDeployConfig "anarion.lan" self.nixosConfigurations.anarion;
          palantir = mkDeployConfig "palantir.lan" self.nixosConfigurations.palantir;
        };

      checks = builtins.mapAttrs (system: deployLib: deployLib.deployChecks self.deploy) deploy-rs.lib;
    };
}
