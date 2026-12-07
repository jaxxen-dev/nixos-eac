<!-- SPDX-License-Identifier: MIT
  -- Copyright (C) 2026 Jaxxen
  -->

# nixos-eac

[![check](https://github.com/jaxxen-dev/nixos-eac/actions/workflows/check.yml/badge.svg)](https://github.com/jaxxen-dev/nixos-eac/actions/workflows/check.yml)

**Easy Anti-Cheat Linux v2 compliance for NixOS.** nixos-eac makes your NixOS system compatible
with games protected by EAC v2, like Fortnite.

EAC v2 only lets a protected game run when the whole boot chain is signed by a key Epic trusts,
the kernel is locked down, only signed modules load, and the TPM's boot log proves it. NixOS has
no such key. nixos-eac builds a second NixOS system from your own configuration that boots
CachyOS's signed EAC kernel and signed NVIDIA modules, byte-for-byte, through CachyOS's signed
systemd-boot. Your regular boot stays exactly as it is.

It also enforces EAC compliance at build time: a configuration that can't produce a compliant
EAC boot doesn't build.

---

## How it works

```mermaid
flowchart LR
    fw["UEFI firmware<br/>Secure Boot, TPM 2.0"]
    lzb["lanzaboote's systemd-boot<br/>signed with your key"]
    cachy["CachyOS's systemd-boot<br/>signed by the CachyOS EAC CA"]
    regular["Your NixOS system"]
    eac["The EAC system<br/>CachyOS's signed kernel,<br/>your NixOS userspace"]

    fw -->|every boot| lzb --> regular
    fw -->|once, after eac-boot| cachy --> eac
```

- Your regular boot is lanzaboote's, unchanged.
- The EAC system is your configuration with CachyOS's kernel and EAC's kernel settings swapped
  in. Every rebuild builds it, but it isn't a specialisation, so lanzaboote never installs it.
- `eac-boot` puts the EAC system's kernel and initrd on the ESP behind CachyOS's signed
  systemd-boot and boots it once through `BootNext`.
- Every link of that chain is signed by a key Epic trusts, so the EAC boot is compliant.

---

## Requirements

- An x86_64 UEFI machine with Secure Boot, TPM 2.0 and the IOMMU enabled in the firmware.
- Firmware that actually verifies boot files. Some MSI boards ship with an Image Execution Policy
  that doesn't: set it to Deny Execute, or Secure Boot to Maximum Security.
- [lanzaboote](https://github.com/nix-community/lanzaboote) with `autoGenerateKeys` and
  `autoEnrollKeys`, so that sbctl's keys are in charge of the firmware.
- For NVIDIA, a Turing or newer GPU (GTX 16, RTX 20 and later) on the open kernel modules. AMD and
  Intel graphics need nothing extra, but haven't been tested.
- A polkit authentication agent in your session, for the prompt EAC's installer shows.

---

## Quick start

1. Add nixos-eac to your flake:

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

2. Rebuild and reboot. Once Secure Boot is on with lanzaboote's keys, `eac.autoEnrollKeys` adds
   the CachyOS EAC CA to the Secure Boot database, signed with your KEK, and creates the
   `NixOS EAC` firmware boot entry. Without it, run `sudo eac-setup` once instead.

3. Install the game from your regular boot, then reboot into the EAC system:

   ```bash
   sudo eac-boot
   ```

4. Check the EAC boot, then start the game. On its first launch, EAC asks for authentication to
   install its service.

   ```bash
   sudo eac-status
   ```

---

## Options

| Option | Default | What it does |
| --- | --- | --- |
| `eac.enable` | `false` | Builds the EAC system, adds the commands and enforces EAC compliance |
| `eac.autoEnrollKeys.enable` | `false` | Adds the CachyOS EAC CA to `db` and creates the firmware entry on its own, once Secure Boot is on |
| `eac.default` | `false` | Boots the EAC system by default, instead of once through `eac-boot` |

## Commands

| Command | What it does |
| --- | --- |
| `eac-setup` | Asks, then adds the CachyOS EAC CA to `db` with lanzaboote's keys, saving the keys from before and after to `/var/lib/nixos-eac`. Then installs CachyOS's signed systemd-boot and the `NixOS EAC` firmware entry |
| `eac-boot` | Copies the EAC system to the ESP and reboots into it once |
| `eac-status` | CachyOS's checker. In the regular boot it checks the boot files, in the EAC boot every requirement |

All three need root.

### Booting the EAC system by default

`eac.default = true` skips the reboot. Every rebuild then replaces lanzaboote's systemd-boot on
the ESP (`\EFI\BOOT\BOOTX64.EFI` and `\EFI\systemd\systemd-bootx64.efi`) with CachyOS's signed
one, which boots the EAC system by default, and points it at the new generation:

- It doesn't depend on `BootOrder`, which some firmware resets.
- Your regular generations stay in the boot menu.
- The EAC kernel and initrd stay on the ESP between boots, where `eac-boot` would otherwise copy
  them fresh each time.
- Turning it off and rebuilding lets lanzaboote put its own systemd-boot back.

> [!WARNING]
> Turn `eac.default` on only once Secure Boot and the CachyOS EAC CA are set up, and leave it off
> when installing NixOS. If the firmware still trusts the CA from an earlier install, the
> installer would make the EAC system the first thing to boot, before lanzaboote's own keys are
> enrolled.

---

## EAC compliance policy

nixos-eac checks EAC compliance when your system builds. The build fails unless:

- the system is `x86_64-linux`
- lanzaboote is enabled with `autoGenerateKeys` and `autoEnrollKeys`, the only setup proven to
  leave sbctl's keys in charge of the firmware
- nothing on the EAC boot's kernel command line contradicts EAC's requirements: `lockdown`,
  `lsm`, `iommu.passthrough`, `intel_iommu`, `module.sig_enforce`, `kexec_load_disabled`,
  `iommu=pt|off` and `amd_iommu=pt|off` are all checked
- with NVIDIA, `hardware.nvidia.open = true` and `hardware.nvidia.package` is left at its default
  or set to `config.boot.kernelPackages.nvidiaPackages.stable`, `production` or `latest`, which
  in the EAC system are all the driver matching CachyOS's signed modules

Out-of-tree kernel modules other than NVIDIA's produce a warning, since they can't load in the
EAC boot.

---

## The EAC system

Compared with your regular system, the EAC system has:

- CachyOS's `linux-cachyos-eac` and `linux-cachyos-eac-nvidia-open`, unpacked as-is
- `lockdown=integrity`, `module.sig_enforce=1`, `iommu.passthrough=0`, `intel_iommu=on`,
  `sysctl.kernel.kexec_load_disabled=1` and `lsm=landlock,lockdown,yama,integrity,bpf`
- nix-ld, and the directories EAC's installer writes its service to
- a boot through `\EFI\cachyos-eac\systemd-bootx64.efi`, from a one-shot loader entry that
  `eac-boot` writes and a service removes after boot, or with `eac.default`, from an entry that
  every rebuild updates
- a 15-second warning on the console, before the display manager starts, when anything other than
  CachyOS's signed systemd-boot started it, such as picking `NixOS (EAC)` in lanzaboote's menu

Everything else is your configuration.

---

## Trust and security

### What you trust that you didn't before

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

### What the EAC boot gives up compared with lanzaboote

- Only the kernel's signature is checked. The initrd and the kernel command line come from the
  ESP, and they're measured into the TPM (PCRs 9 and 12) but not enforced. `eac-boot` copies them
  from the Nix store right before rebooting, which leaves no window for an offline change. With
  `eac.default`, they stay on the ESP.
- nix-ld is on, so foreign dynamically linked binaries run.

### What EAC can reach

While a protected game runs, assume EAC can read everything on the machine:

- It runs as root with every capability, so `kernel.yama.ptrace_scope` doesn't stop it from
  reading other processes' memory, and its eBPF programs aren't subject to Yama at all.
- EAC requires lockdown in integrity mode, which still lets root read kernel memory, including
  the LUKS volume key while the disk is unlocked. Confidentiality mode would block that, and EAC
  refuses it.
- Root can read every file.

### What limits it

- The CachyOS kernel and EAC only run in the EAC boot, and EAC's service only while a protected
  game does. Its socket starts it, and it exits with the game.
- It lives in `/usr/local/bin` and `/usr/lib/systemd/system`, so a system that rolls back `/` on
  boot wipes it every reboot.
- Private keys on hardware tokens, like FIDO2 SSH keys or a FIDO2 LUKS unlock, can't be copied,
  only used with a touch.

> [!TIP]
> Treat the EAC boot as a gaming-only session: don't unlock password managers or sign in to
> anything sensitive there. Don't sandbox or restrict EAC's service either. It breaks, and to EAC
> it would look like tampering.

---

## Caveats

- nixos-eac has only been tested on one NixOS system, which has an NVIDIA graphics card.
- All code in nixos-eac was generated by Claude.

---

## Updating CachyOS's packages

`pins.nix` holds every version and hash, and `./update.sh` rewrites it for CachyOS's newest EAC
packages:

- It waits until the kernel, its headers and `nvidia-open` share a version, since CachyOS builds
  them together.
- Every new package has to carry a valid signature from CachyOS's key, fetched from
  keys.openpgp.org by its fingerprint.
- The NVIDIA driver follows the `nvidia-utils` version that `nvidia-open` depends on, and its
  four hashes come along when it changes. A mismatched NVIDIA version fails the build.

`.github/workflows/update.yml` runs it every day and opens or updates a pull request on the
`cachyos-update/auto` branch. Check that out and run `./ci.sh` before merging. The workflow needs
a `PAT` secret with contents and pull request write access to this repository, so that its pull
requests trigger the checks.

---

## Testing

`./ci.sh` runs every check in `.github/workflows/check.yml` and ends with a summary to paste into
pull requests. GitHub runs the `check` job on pushes and pull requests. The `vm` job needs KVM,
so it's disabled there.

| Check | Job | What it covers |
| --- | --- | --- |
| lint | `check` | statix, deadnix and shellcheck |
| flake check | `check` | Both flakes evaluate, including the VM tests, without building them |
| policy | `check` | A compliant host evaluates, and each kind of violation fails with its message |
| eac kernel vm test | `vm` | Boots the EAC system in QEMU and checks the command line, lockdown, signed modules, the LSMs, kexec, the TPM, the IOMMU and the boot warning |
| secure boot vm test | `vm` | In QEMU with Secure Boot and a TPM, lanzaboote generates and enrolls its keys, `eac.autoEnrollKeys` adds the CachyOS EAC CA, `eac-boot` reboots through CachyOS's signed systemd-boot, and `eac-status` passes |
| eac.default vm test | `vm` | The same machine with `eac.default`: a rebuild makes the EAC system the default boot, it boots straight into it, `eac-status` passes, and a rebuild without the option restores the regular boot |

`tests/` is its own flake, so nixos-eac itself has no inputs.

---

## Known issues

- `eac-status` fails `IOMMU is bypassed by` for the PCIe dummy function an AMD APU shows in place
  of a disabled iGPU. EAC doesn't mind it: full Fortnite matches played with it there.
- Fortnite's Performance rendering mode hangs the NVIDIA GPU while a match loads
  (`Xid 109 ... CTX SWITCH TIMEOUT` in the kernel log). DirectX 12 mode works.
- With impermanence, EAC's service is wiped from `/usr` on every boot and reinstalled on the next
  game launch.
- The EAC system's `boot.kernelPackages` only has the kernel and NVIDIA's driver. A host
  configuration that uses anything else from it, such as `config.boot.kernelPackages.v4l2loopback`,
  doesn't evaluate.

---

## License

MIT © 2026 Jaxxen. See [LICENSE](./LICENSE).
