/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
*/

{
  pkgs,
  lanzaboote,
  nixos-eac,
  default ? false,
  removal ? false,
  pcr7 ? false,
  ...
}:
let
  inherit (pkgs) lib;

  readmeRemovalCommands = lib.pipe "${nixos-eac}/README.md" [
    builtins.readFile
    (lib.splitString "## Removing nixos-eac\n")
    (lib.flip lib.elemAt 1)
    (lib.splitString "```bash\n")
    (lib.flip lib.elemAt 1)
    (lib.splitString "```")
    lib.head
  ];
in
pkgs.testers.runNixOSTest {
  name = "nixos-eac-secure-boot${lib.optionalString default "-default"}${lib.optionalString removal "-removal"}${lib.optionalString pcr7 "-pcr7"}";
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
      boot = {
        lanzaboote = {
          pkiBundle = "/var/lib/sbctl";
          autoGenerateKeys.enable = true;
          autoEnrollKeys.enable = true;
        };
        # qemu-vm turns this off for VMs that skip the bootloader, but this one boots through Lanzaboote's
        loader.supportsInitrdSecrets = lib.mkOverride 5 true;
        initrd = {
          secrets."/eac-test-secret" = pkgs.writeText "eac-test-secret" "secret";
          systemd.services.eac-test-secret = {
            wantedBy = [ "initrd.target" ];
            after = [ "initrd-nixos-copy-secrets.service" ];
            before = [ "initrd.target" ];
            unitConfig.DefaultDependencies = false;
            serviceConfig.Type = "oneshot";
            script = "cp /eac-test-secret /run/eac-test-secret";
          };
        };
      };
      eac = {
        enable = true;
        autoEnrollKeys.enable = true;
        inherit default;
      };
      system.switch.enable = default;
      specialisation = {
        regular = lib.mkIf default { configuration.eac.default = lib.mkForce false; };
        removed = lib.mkIf removal { configuration.eac.enable = lib.mkForce false; };
      };

      image.repart.partitions = {
        esp.repartConfig.SizeMinBytes = lib.mkForce "512M";
        root.repartConfig.SizeMinBytes = lib.mkForce "1G";
      };
      virtualisation = {
        memorySize = 2048;
        emptyDiskImages = lib.mkIf pcr7 [ 64 ];
        tpm.enable = true;
        qemu.options = [
          "-machine kernel-irqchip=split"
          "-device intel-iommu,intremap=on"
        ];
      };
      environment.systemPackages = [
        pkgs.cryptsetup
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
          machine.succeed("test -e /run/eac-test-secret")
          print(machine.succeed("eac-status"))

      pcr7 = ${if pcr7 then "True" else "False"}
      luks = "/dev/vdb"

      with subtest("Lanzaboote generates and enrolls its keys"):
          machine.wait_for_unit("generate-sb-keys.service")
          machine.wait_for_unit("prepare-sb-auto-enroll.service")
          if pcr7:
              machine.succeed(
                  "printf hunter2 > /tmp/passphrase",
                  f"cryptsetup luksFormat --batch-mode --type luks2 --pbkdf pbkdf2 --pbkdf-force-iterations 1000 {luks} /tmp/passphrase",
                  f"PASSWORD=hunter2 systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 {luks}",
              )
          machine.reboot()
          machine.wait_for_unit("multi-user.target")
          t.assertIn("Secure Boot: enabled (user)", machine.succeed("bootctl status"))
          machine.succeed("test -e /run/eac-test-secret")
    ''
    + lib.optionalString (!pcr7) ''
      with subtest("eac.autoEnrollKeys adds the CachyOS EAC CA and the firmware entry"):
          machine.wait_for_unit("eac-auto-enroll.service")
          t.assertIn("Appended the CachyOS EAC CA to db", machine.succeed("journalctl -b -u eac-auto-enroll"))
          t.assertNotEqual(eac_bootnum(), "")
          machine.succeed("test -f /boot/EFI/cachyos-eac/systemd-bootx64.efi")
          machine.succeed("systemctl restart eac-auto-enroll")
          t.assertIn("already in db", machine.succeed("journalctl -b -u eac-auto-enroll"))
    ''
    + (
      if pcr7 then
        ''
          with subtest("eac.autoEnrollKeys refuses to change PCR 7 while a TPM2 keyslot is sealed to it"):
              machine.wait_until_succeeds("systemctl is-failed eac-auto-enroll.service")
              journal = machine.succeed("journalctl -b -u eac-auto-enroll")
              t.assertIn("have a TPM2 keyslot sealed to PCR 7", journal)
              t.assertIn("--yes-change-pcr7", journal)
              t.assertEqual(eac_bootnum(), "")
              t.assertIn("is not enrolled", machine.fail("eac-status"))

          with subtest("--yes-change-pcr7 adds the CA anyway"):
              out = machine.succeed("eac-setup --yes --yes-change-pcr7")
              t.assertIn("sealed to PCR 7", out)
              t.assertIn("Appended the CachyOS EAC CA to db", out)
              t.assertNotEqual(eac_bootnum(), "")
        ''
      else if default then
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
      else if removal then
        ''
          ca_cert = "/var/lib/sbctl/keys/custom/db/cachyos-eac-ca.der"

          def der_hashes(directory):
              return sorted(machine.succeed(f"sha256sum {directory}/*.der | cut -d' ' -f1").split())

          def enrolled_db():
              machine.succeed("rm -rf /tmp/enrolled && sbctl --disable-landlock --quiet export-enrolled-keys --dir /tmp/enrolled >/dev/null")
              return der_hashes("/tmp/enrolled/DB")

          with subtest("The README's removal commands put db back and remove the firmware entry and loader"):
              ca = machine.succeed(f"sha256sum {ca_cert} | cut -d' ' -f1").strip()
              before = der_hashes("/var/lib/nixos-eac/keys-*/before/DB")
              t.assertNotIn(ca, before)
              t.assertIn(ca, enrolled_db())
              print(machine.succeed(${builtins.toJSON readmeRemovalCommands}))
              t.assertEqual(enrolled_db(), before)
              machine.succeed(f"test ! -e {ca_cert}")
              t.assertEqual(eac_bootnum(), "")
              machine.succeed("test ! -e /boot/EFI/cachyos-eac")

          with subtest("With nixos-eac off, Lanzaboote boots with Secure Boot on and db stays as it was"):
              uki = machine.succeed("basename /boot/EFI/Linux/*specialisation-removed*.efi").strip()
              machine.succeed(f"bootctl set-oneshot {uki}")
              machine.reboot()
              machine.wait_for_unit("multi-user.target")
              t.assertEqual(efivar("LoaderEntrySelected"), uki)
              t.assertIn("Secure Boot: enabled (user)", machine.succeed("bootctl status"))
              machine.fail("systemctl cat eac-auto-enroll.service")
              t.assertEqual(enrolled_db(), before)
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
