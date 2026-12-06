/* SPDX-License-Identifier: MIT
 * Copyright (C) 2026 Jaxxen
 */

{
  config,
  lib,
  pkgs,
  modulesPath,
  extendModules,
  ...
}:
let
  cfg = config.eac;
  esp = config.boot.loader.efi.efiSysMountPoint;
  lanzaboote = config.boot.lanzaboote or { };
  sbctlKeys = "${lanzaboote.pkiBundle or "/var/lib/sbctl"}/keys";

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

  eacModule =
    { config, ... }:
    let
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
      system.nixos.tags = [ "eac" ];
      boot = {
        kernelPackages = lib.mkForce cachyos.linuxPackages;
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
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            StandardOutput = "journal+console";
            TimeoutStartSec = 60;
          };
          script = ''
            loader=$(tail -c +5 /sys/firmware/efi/efivars/LoaderImageIdentifier-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f 2>/dev/null | tr -d '\0')
            if [ "''${loader,,}" = '\efi\cachyos-eac\systemd-bootx64.efi' ]; then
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
            Set it to config.boot.kernelPackages.nvidiaPackages.latest, which is that driver in the EAC boot.
          '';
        }
      ];
      warnings = lib.optional (unsigned != [ ]) ''
        nixos-eac: these kernel modules aren't signed by CachyOS and won't load in the EAC boot: ${
          lib.concatMapStringsSep ", " lib.getName unsigned
        }
      '';
    };

  eacSystem =
    (extendModules {
      modules = [
        "${modulesPath}/system/activation/no-clone.nix"
        eacModule
      ];
    }).config.system.build.toplevel;

  common = ''
    die() {
      echo "$(basename "$0"): $*" >&2
      exit 1
    }
    if [ "$(id -u)" -ne 0 ]; then
      die "run this with sudo"
    fi

    esp=${esp}
    ca=${cachyos.ca}/cachyos-eac-ca.crt
    label="NixOS EAC"
    loader='\EFI\cachyos-eac\systemd-bootx64.efi'

    ${cachyos.signedByCachyOS}

    enrolled() {
      local tmp der found=1
      tmp=$(mktemp -d)
      if ! sbctl --disable-landlock --quiet export-enrolled-keys --dir "$tmp/keys" >/dev/null; then
        rm -rf "$tmp"
        die "could not read the enrolled Secure Boot keys"
      fi
      openssl x509 -in "$1" -outform DER -out "$tmp/cert.der"
      for der in "$tmp"/keys/DB/*.der; do
        if cmp -s "$der" "$tmp/cert.der"; then
          found=0
        fi
      done
      rm -rf "$tmp"
      return "$found"
    }

    bootnum() {
      local partuuid
      partuuid=$(lsblk -no PARTUUID "$(findmnt -no SOURCE "$esp")")
      efibootmgr | grep -iF "$partuuid" | grep -iF "$loader" \
        | sed -nE "s/^Boot([0-9A-F]{4})[* ] $label\t.*/\1/p" | head -n1 || true
    }
  '';

  runtimeInputs = with pkgs; [
    config.systemd.package
    coreutils
    diffutils
    efibootmgr
    gnugrep
    gnused
    openssl
    sbctl
    sbsigntool
    util-linux
  ];

  eac-status = pkgs.runCommand "eac-status" { nativeBuildInputs = [ pkgs.makeWrapper ]; } ''
    install -Dm755 ${cachyos.eacStatus} $out/bin/eac-status
    substituteInPlace $out/bin/eac-status \
      --replace-fail /usr/share/cachyos-eac/cachyos-eac-ca.crt ${cachyos.ca}/cachyos-eac-ca.crt \
      --replace-fail /boot/vmlinuz-linux-cachyos-eac ${cachyos.kernel}/bzImage \
      --replace-fail "sudo eac-setup boot" "sudo eac-boot"
    patchShebangs $out/bin/eac-status
    wrapProgram $out/bin/eac-status --prefix PATH : ${
      lib.makeBinPath (
        runtimeInputs
        ++ (with pkgs; [
          gawk
          glibc.bin
          gzip
          tpm2-tools
        ])
      )
    }
  '';

  eac-setup = pkgs.writeShellApplication {
    name = "eac-setup";
    inherit runtimeInputs;
    text = ''
      ${common}

      yes=0
      if [ "''${1:-}" = --yes ]; then
        yes=1
      fi

      sb_var() {
        [ "$(tail -c +5 "/sys/firmware/efi/efivars/$1-8be4df61-93ca-11d2-aa0d-00e098032b8c" | od -An -tu1 | tr -d ' ')" = 1 ]
      }

      if ! sb_var SecureBoot; then
        die "Secure Boot is off"
      fi
      if sb_var SetupMode; then
        die "the firmware is in Setup Mode, let lanzaboote enroll your keys first"
      fi
      if [ "$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null)" != 2 ]; then
        die "no TPM 2.0 found"
      fi
      iommu=0
      for table in /sys/firmware/acpi/tables/IVRS* /sys/firmware/acpi/tables/DMAR*; do
        if [ -e "$table" ]; then
          iommu=1
        fi
      done
      if [ "$iommu" -eq 0 ]; then
        die "the IOMMU is off in the firmware settings"
      fi
      if [ ! -f ${sbctlKeys}/KEK/KEK.key ] || [ ! -f ${sbctlKeys}/db/db.pem ]; then
        die "no sbctl keys in ${sbctlKeys}"
      fi

      if enrolled "$ca"; then
        echo "The CachyOS EAC CA is already in db."
      else
        if grep -qi micro-star /sys/class/dmi/id/board_vendor; then
          echo "MSI board: Secure Boot's Image Execution Policy has to be 'Deny Execute' for every device"
          echo "type, or the firmware starts boot files without verifying them and EAC refuses the boot."
        fi
        if [ "$yes" -eq 0 ]; then
          read -r -p "Append the CachyOS EAC CA to db, signed with your KEK? [y/N] " answer
          if [[ $answer != [yY]* ]]; then
            die "aborted"
          fi
        fi

        backup=/var/lib/nixos-eac/keys-$(date +%Y%m%dT%H%M%S)
        mkdir -p "$backup"
        sbctl --disable-landlock --quiet export-enrolled-keys --dir "$backup/before"
        install -Dm644 ${cachyos.ca}/cachyos-eac-ca.der ${sbctlKeys}/custom/db/cachyos-eac-ca.der
        if ! sbctl enroll-keys --append --partial db --custom --ignore-immutable; then
          die "sbctl could not append the CA, see its output above"
        fi
        sbctl --disable-landlock --quiet export-enrolled-keys --dir "$backup/after"

        for var in PK KEK; do
          if ! diff -rq "$backup/before/$var" "$backup/after/$var" >/dev/null; then
            die "$var changed, compare $backup/before and $backup/after"
          fi
        done
        for der in "$backup"/before/DB/*.der; do
          found=0
          for new in "$backup"/after/DB/*.der; do
            if cmp -s "$der" "$new"; then
              found=1
            fi
          done
          if [ "$found" -eq 0 ]; then
            die "$(basename "$der") is missing from db now, compare $backup/before and $backup/after"
          fi
        done
        if ! enrolled "$ca"; then
          die "the CachyOS EAC CA did not make it into db"
        fi
        echo "Appended the CachyOS EAC CA to db. The keys from before and after are in $backup."
      fi

      if ! cmp -s ${cachyos.systemdBoot}/systemd-bootx64.efi "$esp/EFI/cachyos-eac/systemd-bootx64.efi"; then
        install -Dm644 ${cachyos.systemdBoot}/systemd-bootx64.efi "$esp/EFI/cachyos-eac/systemd-bootx64.efi"
      fi

      num=$(bootnum)
      if [ -z "$num" ]; then
        dev=$(findmnt -no SOURCE "$esp")
        efibootmgr --quiet --create-only --disk "/dev/$(lsblk -no PKNAME "$dev")" \
          --part "$(cat "/sys/class/block/$(basename "$dev")/partition")" \
          --label "$label" --loader "$loader"
        num=$(bootnum)
        if [ -z "$num" ]; then
          die "the '$label' firmware entry is missing after creating it"
        fi
      fi
      if ! efibootmgr | grep -q "^Boot$num\*"; then
        efibootmgr --quiet --bootnum "$num" --active
      fi
      # Some firmware ignores BootNext for entries that aren't in BootOrder
      order=$(efibootmgr | sed -n 's/^BootOrder: //p')
      if [[ ",$order," != *",$num,"* ]]; then
        efibootmgr --quiet --bootorder "$order,$num"
      fi
      echo "Firmware entry: Boot$num $label"

      if [ "$yes" -eq 0 ]; then
        echo
        ${eac-status}/bin/eac-status || true
        echo
        echo "Boot into EAC with: sudo eac-boot"
      fi
    '';
  };

  eac-boot = pkgs.writeShellApplication {
    name = "eac-boot";
    inherit runtimeInputs;
    text = ''
      ${common}

      system=${eacSystem}
      entry=nixos-eac.conf

      num=$(bootnum)
      if [ -z "$num" ]; then
        die "there is no '$label' firmware entry, run eac-setup first"
      fi
      if ! enrolled "$ca"; then
        die "the CachyOS EAC CA is not in db, run eac-setup first"
      fi

      copy() {
        install -D -m644 "$1" "$esp/$2.new"
        mv -f "$esp/$2.new" "$esp/$2"
        if [ -n "''${3:-}" ] && ! signed_by_cachyos "$esp/$2"; then
          die "$esp/$2 is not signed only by CachyOS"
        fi
      }
      copy ${cachyos.systemdBoot}/systemd-bootx64.efi EFI/cachyos-eac/systemd-bootx64.efi signed
      copy "$system/kernel" EFI/nixos-eac/vmlinuz signed
      copy "$system/initrd" EFI/nixos-eac/initrd

      mkdir -p "$esp/loader/entries"
      printf 'title NixOS (EAC)\nversion %s\nlinux /EFI/nixos-eac/vmlinuz\ninitrd /EFI/nixos-eac/initrd\noptions init=%s/init %s\n' \
        "$(basename "$system")" "$system" "$(<"$system/kernel-params")" >"$esp/loader/entries/$entry.new"
      mv -f "$esp/loader/entries/$entry.new" "$esp/loader/entries/$entry"

      undo() {
        efibootmgr --quiet --delete-bootnext || true
        bootctl set-oneshot "" || true
        bootctl set-timeout-oneshot "" || true
      }
      if ! { bootctl set-oneshot "$entry" && bootctl set-timeout-oneshot 0 && efibootmgr --quiet --bootnext "$num"; }; then
        undo
        die "could not select the EAC entry for the next boot"
      fi
      echo "Rebooting into $(basename "$system")..."
      if ! systemctl reboot; then
        undo
        die "the reboot did not start"
      fi
    '';
  };
in
{
  options.eac = {
    enable = lib.mkEnableOption "an Easy Anti-Cheat Linux v2 boot, using CachyOS's signed EAC kernel";

    autoEnrollKeys = {
      enable = lib.mkEnableOption "" // {
        description = ''
          Whether to automatically add the CachyOS EAC CA to the Secure Boot database and create the
          EAC firmware boot entry, once Secure Boot is on with lanzaboote's keys.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
        message = "nixos-eac: CachyOS's EAC kernel is x86_64 only.";
      }
      {
        assertion =
          (lanzaboote.enable or false)
          && (lanzaboote.autoGenerateKeys.enable or false)
          && (lanzaboote.autoEnrollKeys.enable or false);
        message = ''
          nixos-eac: EAC is only proven with this lanzaboote setup, which leaves sbctl's keys in
          charge of the firmware so the CachyOS EAC CA can be added to db:
            boot.lanzaboote.enable = true;
            boot.lanzaboote.autoGenerateKeys.enable = true;
            boot.lanzaboote.autoEnrollKeys.enable = true;
        '';
      }
    ];

    environment.systemPackages = [
      eac-setup
      eac-status
    ]
    ++ lib.optional (!config.isSpecialisation) eac-boot;

    systemd.services = {
      eac-boot-cleanup = {
        description = "Remove the one-shot EAC boot entry from the ESP";
        wantedBy = [ "multi-user.target" ];
        unitConfig = {
          RequiresMountsFor = esp;
          ConditionPathExists = "${esp}/loader/entries/nixos-eac.conf";
        };
        serviceConfig.Type = "oneshot";
        script = ''
          rm -rf ${esp}/loader/entries/nixos-eac.conf ${esp}/EFI/nixos-eac
        '';
      };

      eac-auto-enroll = lib.mkIf (cfg.autoEnrollKeys.enable && !config.isSpecialisation) {
        description = "Add the CachyOS EAC CA to db and create the EAC firmware boot entry";
        wantedBy = [ "multi-user.target" ];
        after = [ "generate-sb-keys.service" ];
        unitConfig = {
          RequiresMountsFor = esp;
          ConditionSecurity = "uefi-secureboot";
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${lib.getExe eac-setup} --yes";
        };
      };
    };
  };
}
