<!-- SPDX-License-Identifier: MIT
  -- Copyright (C) 2026 Jaxxen
  -->

# nixos-eac

Easy Anti-Cheat Linux v2 compliance for NixOS, without leaving NixOS.

EAC v2 only lets a protected game run when the whole boot chain is signed by a key Epic
trusts, the kernel is locked down, only signed modules load, and the TPM's boot log
proves it. NixOS has no such key. nixos-eac builds a second, hidden NixOS system from your
own configuration that boots CachyOS's signed EAC kernel and signed NVIDIA modules,
byte-for-byte, through CachyOS's signed systemd-boot. Your normal boot is untouched.

It also enforces policy: builds fail when your configuration can't produce a compliant
EAC boot.

---

## Usage

```nix
{
  inputs.nixos-eac.url = "github:jaxxen-dev/nixos-eac";

  outputs = { nixpkgs, lanzaboote, nixos-eac, ... }: {
    nixosConfigurations.host = nixpkgs.lib.nixosSystem {
      modules = [
        lanzaboote.nixosModules.lanzaboote
        nixos-eac.nixosModules.default
        {
          boot.lanzaboote = {
            enable = true;
            autoGenerateKeys.enable = true;
            autoEnrollKeys.enable = true;
          };
          eac = {
            enable = true;
            autoEnrollKeys.enable = true;
          };
        }
      ];
    };
  };
}
```

With `eac.autoEnrollKeys.enable`, a boot-time service adds the CachyOS EAC CA to the Secure
Boot database (signed with lanzaboote's sbctl KEK) and creates the `NixOS EAC` firmware boot
entry, once Secure Boot is on. Without it, run `sudo eac-setup` once instead.

Then:

```bash
sudo eac-boot
```

reboots once into the EAC system. In it, `sudo eac-status` checks every requirement.

To skip the reboot, `eac.default = true` makes the EAC system the default boot. Every rebuild
then replaces lanzaboote's systemd-boot on the ESP (`\EFI\BOOT\BOOTX64.EFI` and
`\EFI\systemd\systemd-bootx64.efi`) with CachyOS's signed one, which boots the EAC entry by
default, and points that entry at the new generation. It doesn't depend on `BootOrder`, which
some firmware resets. Your regular generations stay in the boot menu. The EAC kernel and initrd
stay on the ESP between boots, where `eac-boot` would otherwise copy them fresh each time.
Turning it off and rebuilding lets lanzaboote put its own systemd-boot back.

Turn `eac.default` on only once Secure Boot and the CachyOS EAC CA are set up, and leave it off
when installing NixOS. If the firmware still trusts the CA from an earlier install, the installer
would make the EAC system the first thing to boot, before lanzaboote's own keys are enrolled.

---

## Policy

The build fails unless:

- the system is `x86_64-linux`
- lanzaboote is enabled with `autoGenerateKeys` and `autoEnrollKeys`, the only setup proven
  to leave sbctl's keys in charge of the firmware
- the EAC boot's kernel command line doesn't contradict EAC's (`lockdown`, `lsm`,
  `iommu.passthrough`, `intel_iommu`, `module.sig_enforce`, `kexec_load_disabled`,
  `iommu=pt|off`, `amd_iommu=pt|off`)
- with NVIDIA, `hardware.nvidia.open = true` and `hardware.nvidia.package` is left at its default
  or set to `config.boot.kernelPackages.nvidiaPackages.stable`, `production` or `latest`, which
  in the EAC system are all the driver matching CachyOS's signed modules

Out-of-tree kernel modules other than NVIDIA's produce a warning, since they can't load in the
EAC boot.

---

## How the EAC system differs

- CachyOS's `linux-cachyos-eac` and `linux-cachyos-eac-nvidia-open`, unpacked as-is
- `lockdown=integrity`, `module.sig_enforce=1`, `iommu.passthrough=0`, `intel_iommu=on`,
  `sysctl.kernel.kexec_load_disabled=1`, `lsm=landlock,lockdown,yama,integrity,bpf`
- nix-ld, and the directories EAC's installer writes its service to
- booted through `\EFI\cachyos-eac\systemd-bootx64.efi` from a one-shot loader entry that
  `eac-boot` writes and a service removes after boot, or with `eac.default`, from an entry that
  every rebuild updates
- when started by any other bootloader, for example by picking `NixOS (EAC)` in lanzaboote's
  menu, a warning stays on the console for 15 seconds before the display manager starts

Everything else is your configuration.

---

## Trust and security

What you trust that you didn't before:

- **CachyOS's builds.** The EAC kernel, its NVIDIA modules and the signed systemd-boot are
  CachyOS's binaries, used as-is. Rebuilding them would drop the signature EAC checks, so you
  trust CachyOS's build machines and signing key. nixos-eac pins them by hash.
- **CachyOS's CA in `db`, for every boot.** Once it's enrolled, your firmware starts anything
  CachyOS signs, including its kernel with an initrd nothing verifies. Someone with access to your
  ESP could add such an entry and make it the default. If `db` already trusts Microsoft's
  third-party UEFI CA, as most do, shim-signed distributions already allowed the same.
- **Epic's EAC service.** On the first launch of a protected game, the game downloads Epic's
  closed-source `easyanticheat_eos` and installs it as a systemd service through pkexec. It runs
  as root without sandboxing, loads eBPF programs into the kernel and reads the TPM's boot log.
  Nothing in your configuration pins or reviews it, and what it sends to Epic isn't documented
  beyond Epic's privacy policy.

What the EAC boot gives up compared with lanzaboote:

- Only the kernel's signature is checked. The initrd and the kernel command line come from the
  ESP, and they're measured into the TPM (PCRs 9 and 12) but not enforced. `eac-boot` copies them
  from the Nix store right before rebooting, which leaves no window for an offline change. With
  `eac.default` they stay on the ESP.
- nix-ld is on, so foreign dynamically linked binaries run.

While a protected game runs, assume EAC can read everything on the machine:

- It runs as root with every capability, so `kernel.yama.ptrace_scope` doesn't stop it from
  reading other processes' memory, and its eBPF programs aren't subject to Yama at all.
- EAC requires lockdown in integrity mode, which still lets root read kernel memory, including
  the LUKS volume key while the disk is unlocked. Confidentiality mode would block that, and EAC
  refuses it.
- Root can read every file.

What limits it:

- The CachyOS kernel and EAC only run in the EAC boot, and EAC's service only while a protected
  game does. Its socket starts it, and it exits with the game.
- It lives in `/usr/local/bin` and `/usr/lib/systemd/system`, so a system that rolls back `/` on
  boot wipes it every reboot.
- Private keys on hardware tokens, like FIDO2 SSH keys or a FIDO2 LUKS unlock, can't be copied,
  only used with a touch.

Treat the EAC boot as a gaming-only session: don't unlock password managers or sign in to
anything sensitive there. Don't sandbox or restrict EAC's service either. It breaks, and to EAC
it would look like tampering.

---

## Caveats

- nixos-eac has only been tested on one NixOS system, which has an NVIDIA graphics card.
- All code in nixos-eac was generated by Claude.

---

## Updating CachyOS's packages

`pins.nix` holds every version and hash. `./update.sh` rewrites it for CachyOS's newest EAC
packages:

- it waits until the kernel, its headers and `nvidia-open` share a version, since CachyOS builds
  them together
- every new package has to carry a valid signature from CachyOS's key, fetched from
  keys.openpgp.org by its fingerprint
- the NVIDIA driver follows the `nvidia-utils` version that `nvidia-open` depends on, and its
  four hashes come along when it changes

`.github/workflows/update.yml` runs it every day and opens or updates a pull request on the
`cachyos-update/auto` branch. Check that out and run `./ci.sh` before merging. The workflow needs
a `PAT` secret with contents and pull request write access to this repository, so that its pull
requests trigger the checks.

A mismatched NVIDIA version still fails the build.

---

## Testing

`./ci.sh` runs every check in `.github/workflows/check.yml` and ends with a summary to paste into
pull requests. GitHub runs the `check` job on pushes and pull requests, but the `vm` job is
disabled there:

- lint: statix, deadnix and shellcheck
- flake check: both flakes evaluate, including the VM tests, without building them
- policy: a compliant host evaluates, and each kind of violation fails with its message
- eac kernel vm test: boots the EAC system in QEMU and checks the command line, lockdown,
  signed modules, the LSMs, kexec, the TPM, the IOMMU and the boot warning
- secure boot vm test: in QEMU with Secure Boot and a TPM, lanzaboote generates and enrolls its
  keys, `eac.autoEnrollKeys` adds the CachyOS EAC CA, `eac-boot` reboots through CachyOS's
  signed systemd-boot, and `eac-status` passes
- eac.default vm test: the same machine with `eac.default`. A rebuild makes the EAC system the
  default boot, it boots straight into it, `eac-status` passes, and a rebuild without the option
  restores the regular boot

The VM tests need KVM. `tests/` is its own flake, so nixos-eac itself has no inputs.

---

## Known issues

- `eac-status` fails `IOMMU is bypassed by` for the PCIe dummy function an AMD APU shows in
  place of a disabled iGPU. EAC doesn't mind it: full Fortnite matches played with it there.
- Fortnite's Performance rendering mode hangs the NVIDIA GPU while a match loads
  (`Xid 109 ... CTX SWITCH TIMEOUT` in the kernel log). DirectX 12 mode works.
- With impermanence, EAC's service is wiped from `/usr` on every boot and reinstalled on the
  next game launch.
- The EAC system's `boot.kernelPackages` only has the kernel and NVIDIA's driver. A host
  configuration that uses anything else from it, such as `config.boot.kernelPackages.v4l2loopback`,
  doesn't evaluate.

---

## License

MIT © 2026 Jaxxen. See [LICENSE](./LICENSE).
