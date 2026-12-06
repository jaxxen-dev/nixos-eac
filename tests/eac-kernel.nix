/* SPDX-License-Identifier: MIT
 * Copyright (C) 2026 Jaxxen
 */

{ pkgs, nixos-eac, ... }:
pkgs.testers.runNixOSTest {
  name = "nixos-eac-kernel";

  nodes.machine = {
    imports = [
      nixos-eac.nixosModules.default
      "${nixos-eac}/eac-system.nix"
    ];
    virtualisation = {
      memorySize = 2048;
      tpm.enable = true;
      qemu.options = [
        "-machine q35,kernel-irqchip=split"
        "-device intel-iommu,intremap=on"
      ];
    };
  };

  testScript =
    { nodes, ... }:
    ''
      machine.wait_for_unit("multi-user.target")

      with subtest("CachyOS's EAC kernel is running"):
          machine.succeed('test "$(uname -r)" = ${nodes.machine.boot.kernelPackages.kernel.modDirVersion}')

      with subtest("The kernel command line carries EAC's options"):
          cmdline = machine.succeed("cat /proc/cmdline").split()
          for expected in ["lockdown=integrity", "iommu.passthrough=0", "intel_iommu=on", "module.sig_enforce=1",
                           "sysctl.kernel.kexec_load_disabled=1", "lsm=landlock,lockdown,yama,integrity,bpf"]:
              key = expected.split("=", 1)[0]
              actual = [arg for arg in cmdline if arg.startswith(key + "=")]
              t.assertEqual(actual, [expected])

      with subtest("The kernel enforces what EAC checks"):
          machine.succeed("grep -F '[integrity]' /sys/kernel/security/lockdown")
          machine.succeed('test "$(cat /sys/module/module/parameters/sig_enforce)" = Y')
          machine.succeed("tr ',' '\\n' < /sys/kernel/security/lsm | grep -Fx bpf")
          machine.succeed('test "$(cat /proc/sys/kernel/kexec_load_disabled)" = 1')
          machine.succeed("test -r /sys/kernel/btf/vmlinux")
          machine.succeed('test "$(cat /sys/class/tpm/tpm0/tpm_version_major)" = 2')
          machine.succeed('grep -Ex "DMA(-FQ)?" "$(readlink -f /sys/class/block/vda/device)/../iommu_group/type"')

      with subtest("CachyOS-signed modules load"):
          machine.succeed("modprobe zram && test -d /sys/module/zram")

      with subtest("EAC's installer has somewhere to put its service"):
          machine.succeed("test -d /usr/local/bin")
          machine.succeed("test -d /usr/lib/systemd/system/sockets.target.d")
          machine.succeed("test -e /lib64/ld-linux-x86-64.so.2")

      with subtest("The boot check warns when CachyOS's systemd-boot didn't start the boot"):
          machine.succeed("journalctl -b -u eac-boot-check | grep -F 'WARNING: this EAC boot was started by an unknown bootloader'")
    '';
}
