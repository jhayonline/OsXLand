{
  description = "HyprOsX — tiling window manager for macOS inspired by Hyprland";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      darwinSystems = builtins.filter (
        system:
        nixpkgs.legacyPackages ? ${system}
        && (builtins.tryEval nixpkgs.legacyPackages.${system}.stdenv.hostPlatform.system).success
      ) [
        "aarch64-darwin"
        "x86_64-darwin"
      ];

      forAllSystems = nixpkgs.lib.genAttrs darwinSystems;

      mkPackage = pkgs: pkgs.callPackage ./nix/package.nix { };

      # the release script writes this cask with the first beta. until then the
      # flake has no hyprosx-beta package and still evaluates
      betaCask = ./Casks + "/hyprosx@beta.rb";
      hasBeta = builtins.pathExists betaCask;
      mkBetaPackage = pkgs: pkgs.callPackage ./nix/package.nix { caskFile = betaCask; };

      hmModule =
        { pkgs, lib, ... }:
        {
          imports = [ ./nix/hm-module.nix ];
          programs.hyprosx.package = lib.mkDefault (
            self.packages.${pkgs.stdenv.hostPlatform.system}.hyprosx or (mkPackage pkgs)
          );
        };
    in
    {
      overlays.default = _final: prev: {
        hyprosx = mkPackage prev;
      };

      homeManagerModules = {
        hyprosx = hmModule;
        default = hmModule;
      };

      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          hyprosx = mkPackage pkgs;
        in
        {
          inherit hyprosx;
          default = hyprosx;
        }
        // nixpkgs.lib.optionalAttrs hasBeta { hyprosx-beta = mkBetaPackage pkgs; }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        import ./nix/checks.nix {
          inherit pkgs;
          inherit (self.packages.${system}) hyprosx;
        }
      );
    };
}
