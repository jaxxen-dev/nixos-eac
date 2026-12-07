/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
*/

{
  config,
  lib,
  pkgs,
  ...
}:
let
  cachyos = import ./cachyos.nix { inherit lib pkgs; };

  lsm = [
    "landlock"
    "lockdown"
    "yama"
    "integrity"
    "bpf"
  ];
  kernelParams = {
    lockdown = "integrity";
    "iommu.passthrough" = "0";
    intel_iommu = "on";
    "module.sig_enforce" = "1";
    "sysctl.kernel.kexec_load_disabled" = "1";
  };
  forbiddenKernelParams = [
    "iommu=pt"
    "iommu=off"
    "amd_iommu=pt"
    "amd_iommu=off"
  ];

  required = kernelParams // {
    lsm = lib.concatStringsSep "," lsm;
  };
  contradicts =
    param:
    let
      kv = builtins.match "([^=]+)=(.*)" param;
    in
    lib.elem param forbiddenKernelParams
    || (kv != null && required ? ${lib.head kv} && required.${lib.head kv} != lib.last kv);
  contradicting = lib.filter contradicts config.boot.kernelParams;
  unsigned = lib.filter (p: p != cachyos.nvidiaModules) config.boot.extraModulePackages;
  inherit (config.hardware) nvidia;
in
{
  eac.isEacSystem = true;
  system.nixos.tags = [ "eac" ];
  boot = {
    kernelPackages = lib.mkForce cachyos.linuxPackages;
    kernelPatches = lib.mkForce [ ];
    kernelParams = lib.mapAttrsToList (k: v: "${k}=${v}") kernelParams;
  };
  security.lsm = lib.mkForce lsm;
  programs.nix-ld.enable = true;
  systemd = {
    # EAC's installer puts easyanticheat_eos and its units here
    tmpfiles.rules = [
      "d /usr/local/bin 0755 root root -"
      "d /usr/lib/systemd/system/sockets.target.d 0755 root root -"
    ];
    services.eac-boot-check = {
      description = "Check that CachyOS's signed systemd-boot started this boot";
      wantedBy = [ "multi-user.target" ];
      before = [ "display-manager.service" ];
      unitConfig.RequiresMountsFor = config.boot.loader.efi.efiSysMountPoint;
      path = [ pkgs.sbsigntool ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StandardOutput = "journal+console";
        TimeoutStartSec = 60;
      };
      script = ''
        ${cachyos.signedByCachyOS}
        loader=$(tail -c +5 /sys/firmware/efi/efivars/LoaderImageIdentifier-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f 2>/dev/null | tr -d '\0')
        if [ -n "$loader" ] && signed_by_cachyos "${config.boot.loader.efi.efiSysMountPoint}''${loader//\\//}"; then
          exit 0
        fi
        echo
        echo "WARNING: this EAC boot was started by ''${loader:-an unknown bootloader}, not CachyOS's signed"
        echo "systemd-boot, so EAC will refuse it. Reboot into your normal system and run: sudo eac-boot"
        echo
        sleep 15
      '';
    };
  };

  assertions = [
    {
      assertion = contradicting == [ ];
      message = "nixos-eac: these kernel parameters contradict EAC's requirements: ${toString contradicting}";
    }
    {
      assertion = nvidia.enabled -> nvidia.open == true;
      message = "nixos-eac: CachyOS only signs NVIDIA's open kernel modules, set hardware.nvidia.open = true.";
    }
    {
      assertion = nvidia.enabled -> nvidia.package.version == cachyos.nvidiaVersion;
      message = ''
        nixos-eac: hardware.nvidia.package is ${nvidia.package.version}, but CachyOS's signed modules need ${cachyos.nvidiaVersion}.
        Leave it at its default, or set it to config.boot.kernelPackages.nvidiaPackages.stable, production or latest,
        which in the EAC boot are all that driver.
      '';
    }
  ];
  warnings =
    lib.optional (unsigned != [ ] && !lib.elem "unsigned-modules" config.eac.silencedWarnings)
      ''
        nixos-eac: these kernel modules aren't signed by CachyOS and won't load in the EAC boot: ${
          lib.concatMapStringsSep ", " lib.getName unsigned
        }. Silence this with eac.silencedWarnings = [ "unsigned-modules" ];
      '';
}
