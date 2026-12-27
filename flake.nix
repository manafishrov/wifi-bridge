{
  nixConfig = {
    extra-substituters = ["https://nixos-raspberrypi.cachix.org"];
    extra-trusted-public-keys = [
      "nixos-raspberrypi.cachix.org-1:4iMO9LXa8BqhU+Rpg6LQKiGa2lsNh/j2oiYLNOQ5sPI="
    ];
  };

  inputs = {
    # Keep this on the same revision as the firmware repository, so both images
    # use the same kernel and packages.
    nixos-raspberrypi.url = "github:nvmd/nixos-raspberrypi/4a675b0cf703b66ba515138472cc6fef1e5fbca4";
    nixpkgs.follows = "nixos-raspberrypi/nixpkgs";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    self,
    nixpkgs,
    nixos-raspberrypi,
    treefmt-nix,
    ...
  }: let
    version = self.shortRev or self.dirtyShortRev or "dev";
    forAllSystems = nixpkgs.lib.genAttrs ["aarch64-linux" "x86_64-linux" "aarch64-darwin"];
  in {
    nixosConfigurations.pi4 = nixos-raspberrypi.lib.nixosSystem {
      specialArgs = {inherit nixos-raspberrypi;};
      modules = [
        nixos-raspberrypi.nixosModules.raspberry-pi-4.base
        nixos-raspberrypi.nixosModules.sd-image
        {image.baseName = nixpkgs.lib.mkForce "wifi-bridge-pi4-${version}";}
        ./nix/bridge.nix
        ./nix/pi4.nix
        ./nix/sd-card.nix
      ];
    };

    packages = forAllSystems (_: rec {
      inherit (self.nixosConfigurations.pi4.config.system.build) sdImage;
      default = sdImage;
    });

    checks = forAllSystems (system: {
      bridge = nixpkgs.lib.nixos.runTest {
        imports = [./nix/test.nix];
        hostPkgs = nixpkgs.legacyPackages.${system};
        defaults.nixpkgs.hostPlatform = builtins.replaceStrings ["darwin"] ["linux"] system;
      };
    });

    formatter = forAllSystems (system:
      (treefmt-nix.lib.evalModule nixpkgs.legacyPackages.${system} {
        projectRootFile = "flake.nix";
        programs = {
          alejandra.enable = true;
          statix.enable = true;
          deadnix.enable = true;
        };
      })
      .config
      .build
      .wrapper);
  };
}
