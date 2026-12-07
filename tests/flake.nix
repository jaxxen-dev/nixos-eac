/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
*/

{
  description = "nixos-eac's tests";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-eac.url = "path:..";
  };

  outputs =
    {
      nixpkgs,
      lanzaboote,
      nixos-eac,
      ...
    }:
    let
      system = "x86_64-linux";
      args = {
        inherit nixpkgs lanzaboote nixos-eac;
        pkgs = import nixpkgs {
          inherit system;
          config.allowUnfree = true;
        };
      };
    in
    {
      checks.${system} = {
        policy = import ./policy.nix args;
        eac-kernel = import ./eac-kernel.nix args;
        secure-boot = import ./secure-boot.nix args;
        secure-boot-default = import ./secure-boot.nix (args // { default = true; });
        secure-boot-removal = import ./secure-boot.nix (args // { removal = true; });
        secure-boot-pcr7 = import ./secure-boot.nix (args // { pcr7 = true; });
      };
    };
}
