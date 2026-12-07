/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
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

  silenced = name: lib.elem name cfg.silencedWarnings;
  # systemd-boot's editor is on unless loader.conf turns it off
  editor = lanzaboote.settings.editor or null;
  editorOn =
    !(
      editor == false
      || lib.elem editor [
        "0"
        "n"
        "no"
        "f"
        "false"
        "off"
      ]
    );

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

    # The ESP's own device, also when an automount is stacked on it
    esp_device() {
      findmnt -no SOURCE -t vfat "$esp" || die "$esp isn't a mounted FAT file system"
    }

    stage() {
      if ! install -D -m644 "$1" "$esp/$2.new"; then
        rm -f "$esp/$2.new"
        die "could not write $esp/$2"
      fi
    }

    commit() {
      if [ "''${2:-}" = signed ] && ! signed_by_cachyos "$esp/$1.new"; then
        rm -f "$esp/$1.new"
        die "$esp/$1 is not signed only by CachyOS"
      fi
      mv -f "$esp/$1.new" "$esp/$1"
    }

    copy() {
      if ! cmp -s "$1" "$esp/$2"; then
        stage "$1" "$2"
        commit "$2" "''${3:-}"
      fi
    }

    # Puts the EAC system $1 on the ESP behind CachyOS's signed systemd-boot
    install_entry() {
      copy ${cachyos.systemdBoot}/systemd-bootx64.efi EFI/cachyos-eac/systemd-bootx64.efi signed
      copy "$1/kernel" EFI/nixos-eac/vmlinuz signed
      # With Lanzaboote, NixOS leaves the initrd secrets for the boot loader installer to append
      if [ -e "$1/append-initrd-secrets" ]; then
        stage "$1/initrd" EFI/nixos-eac/initrd
        if ! "$1/append-initrd-secrets" "$esp/EFI/nixos-eac/initrd.new"; then
          rm -f "$esp/EFI/nixos-eac/initrd.new"
          die "could not append the initrd secrets"
        fi
        commit EFI/nixos-eac/initrd
      else
        copy "$1/initrd" EFI/nixos-eac/initrd
      fi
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
      local dev partuuid
      dev=$(esp_device)
      partuuid=$(lsblk -no PARTUUID "$dev")
      efibootmgr | grep -iF "$partuuid" | grep -iF "$loader" \
        | sed -nE "s/^Boot([0-9A-F]{4})[* ] $label\t.*/\1/p" | head -n1 || true
    }
  '';

  runtimeInputs = with pkgs; [
    config.systemd.package
    coreutils
    cryptsetup
    diffutils
    efibootmgr
    gnugrep
    gnused
    jq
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
      change_pcr7=0
      for arg in "$@"; do
        case $arg in
          --yes) yes=1 ;;
          --yes-change-pcr7) change_pcr7=1 ;;
          *) die "unknown option $arg" ;;
        esac
      done

      # LUKS volumes with a systemd-cryptenroll TPM2 keyslot sealed to PCR 7, directly or through pcrlock
      pcr7_volumes() {
        local dev fstype
        lsblk -rpno PATH,FSTYPE | while read -r dev fstype; do
          if [ "$fstype" = crypto_LUKS ] && cryptsetup luksDump --dump-json-metadata "$dev" 2>/dev/null \
            | jq -e '[.tokens[] | select(.type == "systemd-tpm2")
                | select(((.["tpm2-pcrs"] // []) | index(7)) != null or .tpm2_pcrlock == true)] != []' >/dev/null; then
            echo "$dev"
          fi
        done
      }

      sb_var() {
        [ "$(tail -c +5 "/sys/firmware/efi/efivars/$1-8be4df61-93ca-11d2-aa0d-00e098032b8c" | od -An -tu1 | tr -d ' ')" = 1 ]
      }

      if ! sb_var SecureBoot; then
        die "Secure Boot is off"
      fi
      if sb_var SetupMode; then
        die "the firmware is in Setup Mode, let Lanzaboote enroll your keys first"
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
        mapfile -t volumes < <(pcr7_volumes)
        if [ "''${#volumes[@]}" -gt 0 ]; then
          echo "These LUKS volumes have a TPM2 keyslot sealed to PCR 7:"
          printf '  %s\n' "''${volumes[@]}"
          echo "Adding the CachyOS EAC CA to db changes PCR 7, so those keyslots stop unlocking from the next"
          echo "boot on, and they never unlock in the EAC boot, which measures a different PCR 7 than your"
          echo "regular boot. Have a passphrase or recovery key ready, and re-enroll the keyslots with"
          echo "systemd-cryptenroll after the next boot."
          if [ "$change_pcr7" -eq 0 ]; then
            die "rerun with --yes-change-pcr7 to go ahead anyway, or set eac.autoEnrollKeys.allowPcr7Change"
          fi
        fi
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

      copy ${cachyos.systemdBoot}/systemd-bootx64.efi EFI/cachyos-eac/systemd-bootx64.efi signed

      num=$(bootnum)
      if [ -z "$num" ]; then
        dev=$(esp_device)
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
        efibootmgr --quiet --bootorder "''${order:+$order,}$num"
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

      if [ "$default" = 1 ]; then
        # Without the CA in db the firmware would refuse CachyOS's systemd-boot and boot nothing
        if ! enrolled "$ca"; then
          echo "eac.default: the EAC system isn't the default boot yet, run eac-setup first" >&2
          exit 0
        fi
        install_entry ${eacSystem.config.system.build.toplevel}
        # Lanzaboote puts its own systemd-boot back here on every rebuild, before this runs
        copy ${cachyos.systemdBoot}/systemd-bootx64.efi EFI/BOOT/BOOTX64.EFI signed
        copy ${cachyos.systemdBoot}/systemd-bootx64.efi EFI/systemd/systemd-bootx64.efi signed
        bootctl set-default "$entry"
        echo "eac.default: the EAC system is the default boot"
      elif [ "$(efivar LoaderEntryDefault)" = "$entry" ]; then
        bootctl set-default ""
        rm -rf "$esp/loader/entries/$entry" "$esp/EFI/nixos-eac"
        echo "eac.default: the EAC system is no longer the default boot"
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
          EAC firmware boot entry, once Secure Boot is on with Lanzaboote's keys.
        '';
      };

      allowPcr7Change = lib.mkEnableOption "" // {
        description = ''
          Whether the automatic setup may add the CachyOS EAC CA to db even when a LUKS volume has a
          TPM2 keyslot sealed to PCR 7. Adding the CA changes PCR 7, so such keyslots stop unlocking
          until you re-enroll them, and never unlock in the EAC boot. This passes --yes-change-pcr7 to
          eac-setup.
        '';
      };
    };

    silencedWarnings = lib.mkOption {
      type = lib.types.listOf (
        lib.types.enum [
          "boot-menu-editor"
          "kernel-patches"
          "unsigned-modules"
        ]
      );
      default = [ ];
      example = [ "kernel-patches" ];
      description = ''
        Warnings to silence. nixos-eac fails the build on whatever it can tell breaks EAC compliance,
        and warns about security gaps it can see and about what the EAC system leaves out of your
        configuration:

        - boot-menu-editor: systemd-boot's editor is on, so the EAC entry's kernel command line can be
          edited at the boot menu
        - kernel-patches: the EAC system leaves out boot.kernelPatches
        - unsigned-modules: out-of-tree kernel modules that can't load in the EAC boot
      '';
    };

    default = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to boot the EAC system by default, so protected games run without eac-boot. Every
        nixos-rebuild boot or switch then replaces Lanzaboote's systemd-boot on the ESP with
        CachyOS's signed one, which boots the EAC entry by default and still lists the regular
        generations, and points that entry at the new generation. The EAC kernel and initrd stay on
        the ESP. Turning this off and rebuilding lets Lanzaboote put its own systemd-boot back.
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
          nixos-eac: EAC is only proven with this Lanzaboote setup, which leaves sbctl's keys in
          charge of the firmware so the CachyOS EAC CA can be added to db:
            boot.lanzaboote.enable = true;
            boot.lanzaboote.autoGenerateKeys.enable = true;
            boot.lanzaboote.autoEnrollKeys.enable = true;
        '';
      }
    ];

    warnings = lib.mkIf (!cfg.isEacSystem) (
      lib.optional (editorOn && !silenced "boot-menu-editor") ''
        nixos-eac (security): systemd-boot's editor is on, so anyone at the boot menu can edit the
        NixOS (EAC) entry's kernel command line, for example to add init=/bin/sh. Secure Boot doesn't
        stop that for this entry, unlike for Lanzaboote's. Turn it off with
        boot.loader.systemd-boot.editor = false, or silence this with
        eac.silencedWarnings = [ "boot-menu-editor" ];
      ''
      ++ lib.optional (config.boot.kernelPatches != [ ] && !silenced "kernel-patches") ''
        nixos-eac: the EAC system leaves out boot.kernelPatches (${
          lib.concatMapStringsSep ", " (p: p.name or "unnamed") config.boot.kernelPatches
        }), since CachyOS's signed kernel can't be patched. Your regular kernel keeps them. Silence this
        with eac.silencedWarnings = [ "kernel-patches" ];
      ''
    );

    # Lanzaboote's entries refuse an edited command line under Secure Boot, but the EAC entry can't
    boot.loader.systemd-boot.editor = lib.mkDefault false;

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
          ExecStart = "${lib.getExe eac-setup} --yes${lib.optionalString cfg.autoEnrollKeys.allowPcr7Change " --yes-change-pcr7"}";
        };
      };
    };
  };
}
