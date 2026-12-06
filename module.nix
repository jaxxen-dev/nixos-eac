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

  eacSystem = extendModules {
    modules = [
      "${modulesPath}/system/activation/no-clone.nix"
      ./eac-system.nix
    ];
  };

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
    entry=eac-nixos.conf

    ${cachyos.signedByCachyOS}

    efivar() {
      tail -c +5 "/sys/firmware/efi/efivars/$1-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f" 2>/dev/null | tr -d '\0' || true
    }

    copy() {
      install -D -m644 "$1" "$esp/$2.new"
      mv -f "$esp/$2.new" "$esp/$2"
      if [ -n "''${3:-}" ] && ! signed_by_cachyos "$esp/$2"; then
        die "$esp/$2 is not signed only by CachyOS"
      fi
    }

    # Puts the EAC system $1 on the ESP behind CachyOS's signed systemd-boot
    install_entry() {
      copy ${cachyos.systemdBoot}/systemd-bootx64.efi EFI/cachyos-eac/systemd-bootx64.efi signed
      copy "$1/kernel" EFI/nixos-eac/vmlinuz signed
      copy "$1/initrd" EFI/nixos-eac/initrd
      mkdir -p "$esp/loader/entries"
      printf 'title NixOS (EAC)\nversion %s\nlinux /EFI/nixos-eac/vmlinuz\ninitrd /EFI/nixos-eac/initrd\noptions init=%s/init %s\n' \
        "$(basename "$1")" "$1" "$(<"$1/kernel-params")" >"$esp/loader/entries/$entry.new"
      mv -f "$esp/loader/entries/$entry.new" "$esp/loader/entries/$entry"
    }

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
        if grep -qis micro-star /sys/class/dmi/id/board_vendor; then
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

      system=${eacSystem.config.system.build.toplevel}

      num=$(bootnum)
      if [ -z "$num" ]; then
        die "there is no '$label' firmware entry, run eac-setup first"
      fi
      if ! enrolled "$ca"; then
        die "the CachyOS EAC CA is not in db, run eac-setup first"
      fi

      install_entry "$system"

      undo() {
        efibootmgr --quiet --delete-bootnext || true
        bootctl set-oneshot "" || true
      }
      if ! { bootctl set-oneshot "$entry" && efibootmgr --quiet --bootnext "$num"; }; then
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

  eac-default = pkgs.writeShellApplication {
    name = "eac-default";
    inherit runtimeInputs;
    text = ''
      ${common}

      default=${if cfg.default then "1" else "0"}
      num=$(bootnum)
      order=$(efibootmgr | sed -n 's/^BootOrder: //p')
      others=$(tr ',' '\n' <<<"$order" | grep -vx "''${num:-none}" | paste -sd, - || true)

      if [ "$default" = 1 ]; then
        if [ -z "$num" ] || ! enrolled "$ca"; then
          echo "eac.default: the EAC system isn't the default boot yet, run eac-setup first" >&2
          exit 0
        fi
        install_entry ${eacSystem.config.system.build.toplevel}
        bootctl set-default "$entry"
        if [ "''${order%%,*}" != "$num" ]; then
          efibootmgr --quiet --bootorder "$num''${others:+,$others}"
        fi
        echo "eac.default: the EAC system is the default boot"
      else
        if [ "$(efivar LoaderEntryDefault)" = "$entry" ]; then
          bootctl set-default ""
          rm -rf "$esp/loader/entries/$entry" "$esp/EFI/nixos-eac"
          echo "eac.default: the EAC system is no longer the default boot"
        fi
        if [ -n "$num" ] && [ "''${order%%,*}" = "$num" ]; then
          efibootmgr --quiet --bootorder "''${others:+$others,}$num"
        fi
      fi
    '';
  };

  installBootLoader = pkgs.writeShellScript "install-bootloader-eac" ''
    set -e
    ${config.boot.loader.external.installHook} "$@"
    ${lib.getExe eac-default} || echo "nixos-eac: updating the EAC boot failed, see above" >&2
  '';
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

    default = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to boot the EAC system by default, so protected games run without eac-boot. Every
        rebuild then points the EAC boot entry at the new generation, makes it the default of
        CachyOS's systemd-boot and moves the NixOS EAC firmware entry to the front of BootOrder.
        The EAC kernel and initrd stay on the ESP. Turning this off and rebuilding undoes it.
      '';
    };

    isEacSystem = lib.mkOption {
      type = lib.types.bool;
      default = false;
      internal = true;
      description = "Whether this is the EAC system that nixos-eac builds from the host's configuration.";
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
    ++ lib.optional (!cfg.isEacSystem) eac-boot;

    system.build = lib.mkIf (!cfg.isEacSystem) {
      inherit eacSystem;
      installBootLoader = lib.mkIf (lanzaboote.enable or false) (lib.mkForce installBootLoader);
    };

    systemd.services = {
      eac-boot-cleanup = lib.mkIf (!cfg.default) {
        description = "Remove the one-shot EAC boot entry from the ESP";
        wantedBy = [ "multi-user.target" ];
        unitConfig = {
          RequiresMountsFor = esp;
          ConditionPathExists = "${esp}/loader/entries/eac-nixos.conf";
        };
        serviceConfig.Type = "oneshot";
        script = ''
          rm -rf ${esp}/loader/entries/eac-nixos.conf ${esp}/EFI/nixos-eac
        '';
      };

      eac-auto-enroll = lib.mkIf (cfg.autoEnrollKeys.enable && !cfg.isEacSystem) {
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
