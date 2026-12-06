/* SPDX-License-Identifier: MIT
 * Copyright (C) 2026 Jaxxen
 */

{
  pkgs,
  nixpkgs,
  lanzaboote,
  nixos-eac,
  ...
}:
let
  inherit (nixpkgs) lib;

  host =
    modules:
    nixpkgs.lib.nixosSystem {
      modules = [
        lanzaboote.nixosModules.lanzaboote
        nixos-eac.nixosModules.default
        {
          nixpkgs.pkgs = pkgs;
          system.stateVersion = "26.05";
          fileSystems."/" = {
            device = "/dev/vda";
            fsType = "ext4";
          };
          boot.lanzaboote = {
            enable = true;
            pkiBundle = "/var/lib/sbctl";
            autoGenerateKeys.enable = true;
            autoEnrollKeys.enable = true;
          };
          services.xserver.videoDrivers = [ "nvidia" ];
          hardware.nvidia.open = true;
          eac.enable = true;
        }
      ]
      ++ modules;
    };

  failed = system: map (a: a.message) (lib.filter (a: !a.assertion) system.config.assertions);
  messages = modules: failed (host modules) ++ failed (host modules).config.system.build.eacSystem;

  fails =
    name: needle: modules:
    let
      found = messages modules;
    in
    lib.assertMsg (lib.any (lib.hasInfix needle) found)
      "${name}: expected a failed assertion containing '${needle}', got ${builtins.toJSON found}";

  warns =
    name: needle: modules:
    let
      found = (host modules).config.system.build.eacSystem.config.warnings;
    in
    lib.assertMsg (lib.any (lib.hasInfix needle) found)
      "${name}: expected a warning containing '${needle}', got ${builtins.toJSON found}";

  good = host [ ];
in
assert lib.assertMsg (messages [ ] == [ ])
  "a compliant host has failed assertions: ${builtins.toJSON (messages [ ])}";
assert builtins.isString good.config.system.build.toplevel.drvPath;
assert fails "lanzaboote without auto-enrolled keys" "only proven with this lanzaboote setup" [
  { boot.lanzaboote.autoEnrollKeys.enable = lib.mkForce false; }
];
assert fails "iommu=pt" "contradict EAC's requirements: iommu=pt" [
  { boot.kernelParams = [ "iommu=pt" ]; }
];
assert fails "lockdown=confidentiality" "contradict EAC's requirements: lockdown=confidentiality" [
  { boot.kernelParams = [ "lockdown=confidentiality" ]; }
];
assert fails "closed NVIDIA modules" "only signs NVIDIA's open kernel modules" [
  { hardware.nvidia.open = lib.mkForce false; }
];
assert fails "mismatched NVIDIA driver" "CachyOS's signed modules need" [
  { hardware.nvidia.package = lib.mkForce pkgs.linuxPackages.nvidiaPackages.legacy_580; }
];
assert warns "unsigned out-of-tree module" "won't load in the EAC boot: v4l2loopback" [
  { boot.extraModulePackages = [ pkgs.linuxPackages.v4l2loopback ]; }
];
pkgs.runCommand "nixos-eac-policy" { } "touch $out"
