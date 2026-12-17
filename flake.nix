{
  description = "Lama bytecode frequency analysis and control-flow verification";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    blueprint = {
      url = "github:numtide/blueprint";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    devshell = {
      url = "github:numtide/devshell";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    lama-flake = {
      url = "github:dmfrpro/lama-flake";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.blueprint.follows = "blueprint";
    };
    lamavm = {
      url = "github:dmfrpro/lamavm";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.blueprint.follows = "blueprint";
      inputs.devshell.follows = "devshell";
      inputs.treefmt-nix.follows = "treefmt-nix";
      inputs.lama-flake.follows = "lama-flake";
    };
  };

  outputs =
    inputs:
    let
      blueprint = inputs.blueprint {
        inherit inputs;
        systems = [ "x86_64-linux" ];
        nixpkgs.config.allowUnfree = true;
        nixpkgs.overlays = [
          inputs.lama-flake.overlays.default
          (import ./packages/lama-freq/overlay.nix)
        ];
      };
    in
    blueprint
    // {
      overlays.default = import ./packages/lama-freq/overlay.nix;
      checks = { };
    };
}
