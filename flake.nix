{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    baskingspot = {
      url = "github:baskingspot/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      self,
      flake-parts,
      nixpkgs,
      baskingspot,
      ...
    }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      perSystem =
        { system, ... }:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ baskingspot.overlays.default ];
          };
          # The floor in build.zig.zon picks the release line, and the newest
          # patch in it is the compiler.
          toolchain = pkgs.zig-bin.fromBuildZon ./build.zig.zon;
        in
        {
          formatter = pkgs.nixfmt-tree;

          packages = rec {
            whodis = pkgs.callPackage ./nix/package.nix { };
            default = whodis;
          };

          checks.whodis = self.packages.${system}.whodis;

          devShells.default = pkgs.mkShell {
            inputsFrom = [ baskingspot.devShells.${system}.shed ];
            packages = with pkgs; [
              toolchain.complete
              actionlint
              just
              oxfmt
              pinact
              zizmor
            ];
          };
        };
    };
}
