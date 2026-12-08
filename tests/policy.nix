/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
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
    lib.assertMsg (lib.any (lib.hasInfix needle) found) "${name}: expected a failed assertion containing '${needle}', got ${builtins.toJSON found}";

  warnings =
    modules:
    lib.filter (lib.hasPrefix "nixos-eac") (
      (host modules).config.warnings ++ (host modules).config.system.build.eacSystem.config.warnings
    );

  warns =
    name: needle: modules:
    let
      found = warnings modules;
    in
    lib.assertMsg (lib.any (lib.hasInfix needle) found) "${name}: expected a warning containing '${needle}', got ${builtins.toJSON found}";

  quiet =
    name: modules:
    let
      found = warnings modules;
    in
    lib.assertMsg (
      found == [ ]
    ) "${name}: expected no nixos-eac warnings, got ${builtins.toJSON found}";

  autoEnroll =
    modules:
    (host ([ { eac.autoEnrollKeys.enable = true; } ] ++ modules))
    .config.systemd.services.eac-auto-enroll.serviceConfig.ExecStart;

  kernelPatch.boot.kernelPatches = [
    {
      name = "example";
      patch = null;
    }
  ];
  v4l2loopback.boot.extraModulePackages = [ pkgs.linuxPackages.v4l2loopback ];
  # Picks its patch by kernel version, as SENix does
  versionDependentPatch =
    { config, ... }:
    {
      boot.kernelPatches = lib.optionals (lib.versionAtLeast config.system.build.kernel.version "6.0") [
        {
          name = "version-dependent";
          patch = null;
        }
      ];
    };

  good = host [ ];
in
assert lib.assertMsg (
  messages [ ] == [ ]
) "a compliant host has failed assertions: ${builtins.toJSON (messages [ ])}";
assert builtins.isString good.config.system.build.toplevel.drvPath;
assert fails "Lanzaboote without auto-enrolled keys" "only proven with this Lanzaboote setup" [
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
  v4l2loopback
];
assert quiet "silenced out-of-tree module" [
  v4l2loopback
  { eac.silencedWarnings = [ "unsigned-modules" ]; }
];
assert quiet "a compliant host" [ ];
assert lib.assertMsg (
  !good.config.boot.loader.systemd-boot.editor
) "nixos-eac doesn't turn systemd-boot's editor off by default";
assert warns "systemd-boot's editor" "anyone at the boot menu can edit" [
  { boot.loader.systemd-boot.editor = true; }
];
assert quiet "silenced systemd-boot editor" [
  {
    boot.loader.systemd-boot.editor = true;
    eac.silencedWarnings = [ "boot-menu-editor" ];
  }
];
assert warns "kernel patches" "leaves out boot.kernelPatches (example)" [ kernelPatch ];
assert builtins.isString
  (host [ kernelPatch ]).config.system.build.eacSystem.config.system.build.toplevel.drvPath;
assert quiet "silenced kernel patches" [
  kernelPatch
  { eac.silencedWarnings = [ "kernel-patches" ]; }
];
assert builtins.isString
  (host [ versionDependentPatch ]).config.system.build.eacSystem.config.system.build.toplevel.drvPath;
assert lib.assertMsg (
  good.config.system.build.eacSystem.config.boot.kernelPackages.kernel ? modules
) "the EAC kernel has no modules attribute, which modules like SENix read";
assert lib.assertMsg (
  !lib.hasInfix "--yes-change-pcr7" (autoEnroll [ ])
) "eac.autoEnrollKeys agrees to change PCR 7 by default";
assert lib.assertMsg (lib.hasInfix "--yes-change-pcr7" (autoEnroll [
  { eac.autoEnrollKeys.allowPcr7Change = true; }
])) "eac.autoEnrollKeys.allowPcr7Change doesn't reach eac-setup";
pkgs.runCommand "nixos-eac-policy" { } "touch $out"
