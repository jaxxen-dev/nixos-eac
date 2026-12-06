/* SPDX-License-Identifier: MIT
 * Copyright (C) 2026 Jaxxen
 */

{
  pkgs,
  lanzaboote,
  nixos-eac,
  default ? false,
  ...
}:
pkgs.testers.runNixOSTest {
  name = "nixos-eac-secure-boot${pkgs.lib.optionalString default "-default"}";
  globalTimeout = 10 * 60;

  nodes.machine =
    { lib, pkgs, ... }:
    {
      imports = [
        lanzaboote.nixosModules.lanzaboote
        "${lanzaboote}/nix/tests/lanzaboote/common/lanzaboote.nix"
        nixos-eac.nixosModules.default
      ];

      lanzabooteTest = {
        keyFixture = false;
        persistentRoot = true;
      };
      boot.lanzaboote = {
        pkiBundle = "/var/lib/sbctl";
        autoGenerateKeys.enable = true;
        autoEnrollKeys.enable = true;
      };
      eac = {
        enable = true;
        autoEnrollKeys.enable = true;
        inherit default;
      };
      system.switch.enable = default;
      specialisation = lib.mkIf default {
        regular.configuration.eac.default = lib.mkForce false;
      };

      image.repart.partitions = {
        esp.repartConfig.SizeMinBytes = lib.mkForce "512M";
        root.repartConfig.SizeMinBytes = lib.mkForce "1G";
      };
      virtualisation = {
        memorySize = 2048;
        tpm.enable = true;
        qemu.options = [
          "-machine kernel-irqchip=split"
          "-device intel-iommu,intremap=on"
        ];
      };
      environment.systemPackages = [
        pkgs.efibootmgr
        pkgs.sbctl
      ];
    };

  testScript =
    { nodes, ... }:
    (import "${lanzaboote}/nix/tests/lanzaboote/common/image-helper.nix" { inherit (nodes) machine; })
    + ''
      eac_kernel = "${nodes.machine.system.build.eacSystem.config.boot.kernelPackages.kernel.modDirVersion}"
      entry = "/boot/loader/entries/eac-nixos.conf"

      def efivar(name):
          return machine.succeed(
              f"tail -c +5 /sys/firmware/efi/efivars/{name}-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f 2>/dev/null | tr -d '\\0' || true"
          ).strip()

      def eac_bootnum():
          return machine.succeed("efibootmgr | sed -nE 's/^Boot([0-9A-F]{4})[* ] NixOS EAC\\t.*/\\1/p'").strip()

      def first_in_boot_order():
          return machine.succeed("efibootmgr | sed -n 's/^BootOrder: //p'").strip().split(",")[0]

      cachyos_loader = "/boot/EFI/cachyos-eac/systemd-bootx64.efi"
      loaders = ["/boot/EFI/BOOT/BOOTX64.EFI", "/boot/EFI/systemd/systemd-bootx64.efi"]

      def check_eac_boot(loader):
          machine.succeed(f'test "$(uname -r)" = {eac_kernel}')
          t.assertEqual(efivar("LoaderImageIdentifier").lower(), loader)
          machine.fail("journalctl -b -u eac-boot-check | grep -F WARNING")
          print(machine.succeed("eac-status"))

      with subtest("lanzaboote generates and enrolls its keys"):
          machine.wait_for_unit("generate-sb-keys.service")
          machine.wait_for_unit("prepare-sb-auto-enroll.service")
          machine.reboot()
          machine.wait_for_unit("multi-user.target")
          t.assertIn("Secure Boot: enabled (user)", machine.succeed("bootctl status"))

      with subtest("eac.autoEnrollKeys adds the CachyOS EAC CA and the firmware entry"):
          machine.wait_for_unit("eac-auto-enroll.service")
          t.assertIn("Appended the CachyOS EAC CA to db", machine.succeed("journalctl -b -u eac-auto-enroll"))
          t.assertNotEqual(eac_bootnum(), "")
          machine.succeed("test -f /boot/EFI/cachyos-eac/systemd-bootx64.efi")
          machine.succeed("systemctl restart eac-auto-enroll")
          t.assertIn("already in db", machine.succeed("journalctl -b -u eac-auto-enroll"))
    ''
    + (
      if default then
        ''
          with subtest("A rebuild with eac.default makes the EAC system the default boot"):
              machine.succeed("/run/current-system/bin/switch-to-configuration boot")
              t.assertEqual(efivar("LoaderEntryDefault"), "eac-nixos.conf")
              for path in loaders:
                  machine.succeed(f"cmp {cachyos_loader} {path}")
              t.assertNotEqual(first_in_boot_order(), eac_bootnum())
              machine.reboot()
              machine.wait_for_unit("multi-user.target")
              check_eac_boot("\\efi\\boot\\bootx64.efi")
              machine.succeed(f"test -e {entry}")

          with subtest("A rebuild without eac.default restores the regular boot"):
              machine.succeed("/nix/var/nix/profiles/system/specialisation/regular/bin/switch-to-configuration boot")
              t.assertEqual(efivar("LoaderEntryDefault"), "")
              for path in loaders:
                  machine.fail(f"cmp {cachyos_loader} {path}")
              machine.succeed(f"test ! -e {entry}")
              machine.reboot()
              machine.wait_for_unit("multi-user.target")
              machine.succeed(f'test "$(uname -r)" != {eac_kernel}')
        ''
      else
        ''
          with subtest("eac-boot reboots into the EAC system through CachyOS's systemd-boot"):
              machine.succeed("systemd-run --no-block $(command -v eac-boot)")
              machine.connected = False
              machine.wait_for_unit("multi-user.target")
              check_eac_boot("\\efi\\cachyos-eac\\systemd-bootx64.efi")
              machine.wait_until_succeeds(f"test ! -e {entry}")
        ''
    );
}
