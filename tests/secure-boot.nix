/* SPDX-License-Identifier: MIT
 * Copyright (C) 2026 Jaxxen
 */

{
  pkgs,
  lanzaboote,
  nixos-eac,
  ...
}:
pkgs.testers.runNixOSTest {
  name = "nixos-eac-secure-boot";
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
      loader_id = "/sys/firmware/efi/efivars/LoaderImageIdentifier-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"

      with subtest("lanzaboote generates and enrolls its keys"):
          machine.wait_for_unit("generate-sb-keys.service")
          machine.wait_for_unit("prepare-sb-auto-enroll.service")
          machine.reboot()
          machine.wait_for_unit("multi-user.target")
          t.assertIn("Secure Boot: enabled (user)", machine.succeed("bootctl status"))

      with subtest("eac.autoEnrollKeys adds the CachyOS EAC CA and the firmware entry"):
          machine.wait_for_unit("eac-auto-enroll.service")
          t.assertIn("Appended the CachyOS EAC CA to db", machine.succeed("journalctl -b -u eac-auto-enroll"))
          machine.succeed("efibootmgr | grep -F 'NixOS EAC'")
          machine.succeed("test -f /boot/EFI/cachyos-eac/systemd-bootx64.efi")
          machine.succeed("systemctl restart eac-auto-enroll")
          t.assertIn("already in db", machine.succeed("journalctl -b -u eac-auto-enroll"))

      with subtest("eac-boot reboots into the EAC system through CachyOS's systemd-boot"):
          machine.succeed("systemd-run --no-block $(command -v eac-boot)")
          machine.connected = False
          machine.wait_for_unit("multi-user.target")
          machine.succeed('test "$(uname -r)" = ${nodes.machine.system.build.eacSystem.config.boot.kernelPackages.kernel.modDirVersion}')
          t.assertEqual(
              machine.succeed(f"tail -c +5 {loader_id} | tr -d '\\0'").strip().lower(),
              "\\efi\\cachyos-eac\\systemd-bootx64.efi",
          )
          machine.fail("journalctl -b -u eac-boot-check | grep -F WARNING")
          machine.wait_until_succeeds("test ! -e /boot/loader/entries/nixos-eac.conf")

      with subtest("eac-status passes"):
          print(machine.succeed("eac-status"))
    '';
}
