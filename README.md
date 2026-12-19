<!-- SPDX-License-Identifier: MIT
  -- Copyright (C) 2026 Jaxxen
  -->

# nixos-eac

[![check](https://github.com/jaxxen-dev/nixos-eac/actions/workflows/check.yml/badge.svg)](https://github.com/jaxxen-dev/nixos-eac/actions/workflows/check.yml)

**Easy Anti-Cheat Linux v2 compliance for NixOS.** nixos-eac makes your NixOS system compatible
with games protected by EAC v2, like Fortnite.

EAC v2 only lets a protected game run on a boot it can verify: Secure Boot, a bootloader and
kernel signed by a key Epic trusts, a locked-down kernel that only loads signed modules, kexec
disabled, the IOMMU on, the BPF security module loaded, and the TPM's boot log to prove it. No
NixOS kernel is signed by such a key. nixos-eac builds a second system from your own NixOS
configuration that runs CachyOS's signed EAC kernel, and with NVIDIA its signed open modules,
unmodified. It boots that system through CachyOS's signed systemd-boot, next to your regular
Lanzaboote boot.

nixos-eac also enforces EAC compliance at build time: the [policy](#eac-compliance-policy) fails
the build on configurations it knows would break EAC's requirements. `eac-setup` and `eac-status`
check what a build can't see, like the firmware's Secure Boot, TPM and IOMMU settings.

---

## How it works

```mermaid
flowchart LR
    fw["UEFI firmware<br/>Secure Boot, TPM 2.0"]
    lzb["Lanzaboote's systemd-boot<br/>signed with your key"]
    cachy["CachyOS's systemd-boot<br/>signed by the CachyOS EAC CA"]
    regular["Your NixOS system"]
    eac["The EAC system<br/>CachyOS's signed kernel,<br/>the rest of your configuration"]

    fw -->|by default| lzb --> regular
    fw -->|once, after eac-boot| cachy --> eac
```

- Your regular boot is still Lanzaboote's, with your kernel. nixos-eac adds the CachyOS EAC CA to
  `db`, the firmware's list of trusted signing certificates, and a `NixOS EAC` firmware boot entry
  for CachyOS's systemd-boot.
- The EAC system is your configuration with CachyOS's kernel, the NVIDIA driver matching its
  modules and EAC's kernel settings swapped in. Every rebuild builds it, but it isn't a
  `specialisation`, so Lanzaboote never installs it.
- `eac-boot` puts the EAC system's kernel, initrd and loader entry on the ESP (EFI system
  partition), behind CachyOS's signed systemd-boot, and boots it once through `BootNext`.
- CachyOS's systemd-boot and kernel are signed by the CachyOS EAC CA, which Epic trusts. The
  initrd and the kernel command line aren't signed (see [Trust and security](#trust-and-security)).
- With [`eac.default`](#booting-the-eac-system-by-default), CachyOS's systemd-boot takes the place
  of Lanzaboote's and boots the EAC system by default.

---

## Requirements

- An x86_64 UEFI machine with Secure Boot, TPM 2.0 and the IOMMU enabled in the firmware.
- Firmware that actually verifies boot files. Some MSI boards ship with an Image Execution Policy
  that doesn't: set it to Deny Execute, or Secure Boot to Maximum Security.
- [Lanzaboote](https://github.com/nix-community/lanzaboote) with `autoGenerateKeys` and
  `autoEnrollKeys`, so that sbctl's keys are in charge of the firmware. Lanzaboote can only
  enroll them while the firmware is in Setup Mode, as its
  [guide](https://github.com/nix-community/lanzaboote/blob/v1.2.0/docs/getting-started/enable-secure-boot.md#enter-secure-boot-setup-mode)
  explains.
- A passphrase or recovery key for any LUKS volume that unlocks through the TPM with PCR 7, since
  adding the CachyOS EAC CA changes PCR 7 (see [TPM2 disk unlock](#tpm2-disk-unlock)).
- Room on the ESP for the EAC system's kernel and initrd: about 115 MB on the tested machine,
  whose initrd carries NVIDIA's modules and firmware, and nearly twice that while a rebuild with
  `eac.default` replaces them.
- For NVIDIA, a Turing or newer GPU (GTX 16, RTX 20 and later) on the open kernel modules. AMD and
  Intel graphics need nothing extra, but haven't been tested.
- A polkit authentication agent in your session, for the prompt EAC's installer shows.

---

## Quick start

1. Add Lanzaboote and nixos-eac to your flake, with the Lanzaboote options nixos-eac requires:

   ```nix
   {
     inputs = {
       nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
       lanzaboote = {
         url = "github:nix-community/lanzaboote/v1.2.0";
         inputs.nixpkgs.follows = "nixpkgs";
       };
       nixos-eac.url = "github:jaxxen-dev/nixos-eac";
     };

     outputs = { nixpkgs, lanzaboote, nixos-eac, ... }: {
       nixosConfigurations.host = nixpkgs.lib.nixosSystem {
         modules = [
           ./configuration.nix
           lanzaboote.nixosModules.lanzaboote
           nixos-eac.nixosModules.default
           {
             boot.lanzaboote = {
               enable = true;
               pkiBundle = "/var/lib/sbctl";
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

2. Rebuild and reboot. If Lanzaboote isn't set up yet, put the firmware in Setup Mode first:
   Lanzaboote then generates its keys on the next boot and enrolls them on the reboot after. Once
   Secure Boot is on with Lanzaboote's keys, `eac.autoEnrollKeys` adds the CachyOS EAC CA to `db`,
   signed with your KEK (Key Exchange Key, which authorizes changes to `db`), and creates the
   `NixOS EAC` firmware boot entry. Without it, run `sudo eac-setup` once instead.

3. Install the game from your regular boot, then reboot into the EAC system:

   ```bash
   sudo eac-boot
   ```

4. Check the EAC boot, then start the game. On its first launch, EAC asks for authentication to
   install its service. A plain reboot takes you back to your regular system.

   ```bash
   sudo eac-status
   ```

---

## Options

| Option | Default | What it does |
| --- | --- | --- |
| `eac.enable` | `false` | Builds the EAC system, adds the commands and enforces EAC compliance |
| `eac.autoEnrollKeys.enable` | `false` | Adds the CachyOS EAC CA to `db` and creates the firmware entry on its own, once Secure Boot is on |
| `eac.autoEnrollKeys.allowPcr7Change` | `false` | Lets the automatic setup add the CA even though a LUKS volume has a TPM2 keyslot sealed to PCR 7 (see [TPM2 disk unlock](#tpm2-disk-unlock)) |
| `eac.default` | `false` | Boots the EAC system by default, instead of once through `eac-boot` |
| `eac.silencedWarnings` | `[ ]` | Warnings to silence by name (see [EAC compliance policy](#eac-compliance-policy)) |

### Booting the EAC system by default

`eac.default = true` makes the EAC system what your machine boots, so protected games run without
`eac-boot`. Every `nixos-rebuild boot` or `switch` then replaces Lanzaboote's systemd-boot on the
ESP (`\EFI\BOOT\BOOTX64.EFI` and `\EFI\systemd\systemd-bootx64.efi`) with CachyOS's signed one,
which boots the EAC system by default, and points it at the new generation:

- It doesn't depend on `BootOrder`, whose changes the tested MSI firmware ignored.
- Your regular generations stay in the boot menu.
- Every boot is an EAC boot unless you pick a regular generation, so what
  [Trust and security](#trust-and-security) says about the EAC boot applies all the time.
- The EAC kernel and initrd stay on the ESP between boots, where `eac-boot` would otherwise copy
  them fresh each time.
- Turning it off and rebuilding puts Lanzaboote's systemd-boot back and removes the EAC entry.

> [!WARNING]
> Turn `eac.default` on only once Secure Boot and the CachyOS EAC CA are set up, and leave it off
> when installing NixOS. If the firmware still trusts the CA from an earlier install, the
> installer would make the EAC system the first thing to boot, before Lanzaboote's own keys are
> enrolled.

---

## Commands

| Command | What it does |
| --- | --- |
| `eac-setup` | Checks Secure Boot, the TPM and the IOMMU, asks, then adds the CachyOS EAC CA to `db` with Lanzaboote's keys, saving the keys from before and after to `/var/lib/nixos-eac`. Then installs CachyOS's signed systemd-boot and the `NixOS EAC` firmware entry. It refuses while a LUKS volume has a TPM2 keyslot sealed to PCR 7, unless given `--yes-change-pcr7` |
| `eac-boot` | Puts the EAC system's kernel and initrd on the ESP and reboots into it once |
| `eac-status` | CachyOS's checker. It checks Secure Boot, the TPM, the CA in `db` and the boot files, and in the EAC boot also the running kernel, the IOMMU and which certificate verified the boot |

All three need root.

---

## EAC compliance policy

nixos-eac checks EAC compliance when your system builds. The build fails unless:

- the system is `x86_64-linux`
- Lanzaboote is enabled with `autoGenerateKeys` and `autoEnrollKeys`, the only setup proven to
  leave sbctl's keys in charge of the firmware
- nothing on the EAC boot's kernel command line contradicts EAC's requirements: `lockdown`,
  `lsm`, `iommu.passthrough`, `intel_iommu`, `module.sig_enforce`,
  `sysctl.kernel.kexec_load_disabled`, `iommu=pt|off` and `amd_iommu=pt|off` are all checked
- with NVIDIA, `hardware.nvidia.open = true` and `hardware.nvidia.package` is left at its default
  or set to `config.boot.kernelPackages.nvidiaPackages.stable`, `production` or `latest`, which
  in the EAC system are all the driver matching CachyOS's signed modules

Beyond what EAC needs, nixos-eac doesn't weaken your system. It warns, without failing the
build, about security gaps it can see and about what the EAC system leaves out:

- `boot-menu-editor`: systemd-boot's editor is on, so anyone at the boot menu can edit the
  `NixOS (EAC)` entry's kernel command line. Lanzaboote's own entries refuse that under Secure
  Boot, but the EAC entry can't, so nixos-eac turns the editor off by default.
- `kernel-patches`: the EAC system leaves out `boot.kernelPatches`, since CachyOS's signed kernel
  can't be patched. Your regular kernel keeps them.
- `unsigned-modules`: out-of-tree kernel modules other than NVIDIA's can't load in the EAC boot.
  Ones from a fixed package set, like `pkgs.linuxPackages.v4l2loopback`, produce this warning.
  Ones taken from `config.boot.kernelPackages` stop the EAC system from evaluating instead (see
  [Known issues](#known-issues)).

To silence one, list its name in `eac.silencedWarnings`.

---

## The EAC system

Compared with your regular system, the EAC system has:

- CachyOS's signed `linux-cachyos-eac` kernel and `linux-cachyos-eac-nvidia-open` modules,
  unmodified
- with NVIDIA, the userspace driver matching those modules, which can be a different version from
  your regular system's
- `lockdown=integrity`, `module.sig_enforce=1`, `iommu.passthrough=0`, `intel_iommu=on`,
  `sysctl.kernel.kexec_load_disabled=1` and `lsm=landlock,lockdown,yama,integrity,bpf`
- no `boot.kernelPatches`, since CachyOS's signed kernel can't be patched
- nix-ld, and the directories EAC's installer writes its service to
- a boot through CachyOS's signed systemd-boot, either `\EFI\cachyos-eac\systemd-bootx64.efi`
  with a one-shot loader entry that `eac-boot` writes and a service removes after boot, or, with
  `eac.default`, its copies in place of Lanzaboote's, with an entry that every
  `nixos-rebuild boot` or `switch` updates
- a 15-second warning on the console, before the display manager starts, when anything other than
  CachyOS's signed systemd-boot started it, such as picking `NixOS (EAC)` in Lanzaboote's menu

Everything else is your configuration.

> [!NOTE]
> In the EAC boot, rebuild with `nixos-rebuild boot`, not `switch`. `switch` activates your
> regular system on CachyOS's kernel, and when the two NVIDIA driver versions differ, programs
> started after it fall back to rendering on the CPU until you reboot.

---

## Trust and security

### What you trust that you didn't before

- **CachyOS's builds.** The EAC kernel, its NVIDIA modules and the signed systemd-boot are
  CachyOS's binaries, used as-is. Rebuilding them would drop the signature EAC checks, so you
  trust CachyOS's build machines and signing key. nixos-eac pins them by hash.
- **CachyOS's CA in `db`, for every boot.** Once it's enrolled, your firmware starts anything
  CachyOS signs, including its kernel with an initrd nothing verifies. Someone who can write to
  your ESP, as root or with the disk in hand, could add such an entry and make it the default.
  With Lanzaboote's default `includeMicrosoftKeys`, `db` already trusts Microsoft's third-party
  UEFI CA, which signs the shim other distributions boot through, so the same was possible
  before. Without it, this is new.
- **Epic's EAC service.** On the first launch of a protected game, the game runs Epic's EAC setup,
  which installs the closed-source `easyanticheat_eos` as a systemd service through pkexec. It
  runs as root without sandboxing, loads eBPF programs into the kernel and reads the TPM's boot
  log. Nothing in your configuration pins or reviews it, and what it sends to Epic isn't
  documented beyond Epic's privacy policy.

### What the EAC boot gives up compared with Lanzaboote

- Only systemd-boot and the kernel are signature-checked. The initrd and the kernel command line
  come from the ESP, and they're measured into the TPM's PCRs (platform configuration registers)
  9 and 12, but not enforced. `eac-boot` copies them from the Nix store right before rebooting,
  so changing them while the machine is off means changing the Nix store, which only disk
  encryption protects. With `eac.default`, they stay on the unencrypted ESP between boots. With
  systemd-boot's editor on, anyone at the boot menu could change the command line too, which is
  why nixos-eac turns the editor off by default.
- nix-ld is on, so foreign dynamically linked binaries run.

### TPM2 disk unlock

Adding the CachyOS EAC CA to `db` changes PCR 7 for every boot, and the EAC boot measures a
different PCR 7 than your regular boot. A LUKS keyslot sealed to PCR 7 stops unlocking once the CA
is in, and never unlocks in the EAC boot. `eac-setup` refuses to add the CA while it finds such a
keyslot, unless you pass `--yes-change-pcr7`, or set `eac.autoEnrollKeys.allowPcr7Change` for the
automatic setup. Have a passphrase or recovery key ready, and re-enroll the keyslot with
`systemd-cryptenroll` after the next boot. `eac-setup` only sees keyslots that
`systemd-cryptenroll` made, sealed to PCR 7 directly or through a pcrlock policy.

### What EAC can reach

While a protected game runs, assume EAC can read everything on the machine:

- It runs as root with every capability and loads eBPF programs, which can read any process's
  memory. `kernel.yama.ptrace_scope` doesn't stop that: up to 2 it lets root trace anything, and
  3, which stops even root, doesn't cover eBPF. Whether EAC works with 3 hasn't been tested.
- Lockdown runs in integrity mode, which still lets root read kernel memory, including the LUKS
  volume key while the disk is unlocked. Confidentiality mode would block that, but CachyOS's and
  Bazzite's EAC checkers both require integrity mode, so nixos-eac does too. Whether EAC itself
  refuses confidentiality mode hasn't been tested.
- Root can read every file.

### What limits it

- The CachyOS kernel and EAC only run in the EAC boot, and EAC's service only while a protected
  game does. Its socket starts it, and it exits with the game. With `eac.default`, every boot is
  the EAC boot unless you pick a regular generation.
- It lives in `/usr/local/bin` and `/usr/lib/systemd/system`, so a system that rolls back `/` on
  boot wipes it every reboot, and the game reinstalls it, asking for authentication again, on its
  next launch.
- Private keys on hardware tokens, like FIDO2 SSH keys or a FIDO2 LUKS unlock, can't be copied,
  only used with a touch.

> [!TIP]
> Treat the EAC boot as a gaming-only session: don't unlock password managers or sign in to
> anything sensitive there. Don't sandbox or restrict EAC's service either:
> [eac-services-nix](https://github.com/nonetrix/eac-services-nix), which packages it for NixOS,
> found that it breaks.

---

## Caveats

- Apart from the VM tests, nixos-eac has only been tested on one machine, which has an NVIDIA
  graphics card.
- All code in nixos-eac was generated by Claude.

---

## Removing nixos-eac

1. If `eac.default` is on, turn it off and rebuild, so that Lanzaboote's systemd-boot comes back.
2. Remove nixos-eac from your flake and rebuild, so that nothing adds the CachyOS EAC CA again.
3. With `sbctl` and `efibootmgr` installed, the ESP at `/boot` and `pkiBundle` at
   `/var/lib/sbctl`, take the CA out of `db`, then delete the `NixOS EAC` firmware entry and
   CachyOS's files on the ESP. The second command rewrites `db` with your key and Microsoft's,
   which is what Lanzaboote enrolls by default. If you set `includeFirmwareBuiltinKeys` or
   `includeChecksumsFromTPM`, add `--firmware-builtin` or `--tpm-eventlog`.

   ```bash
   sudo rm /var/lib/sbctl/keys/custom/db/cachyos-eac-ca.der
   sudo sbctl enroll-keys --partial db --microsoft --ignore-immutable
   efibootmgr | sed -nE 's/^Boot([0-9A-F]{4})[* ] NixOS EAC\t.*/\1/p' | xargs -r -n1 sudo efibootmgr --quiet --delete-bootnum --bootnum
   sudo rm -rf /boot/EFI/cachyos-eac /boot/EFI/nixos-eac /boot/loader/entries/eac-nixos.conf
   ```

`/var/lib/nixos-eac` keeps the Secure Boot keys from before and after `eac-setup`. Delete it once
you no longer need them.

---

## Updating CachyOS's packages

`pins.nix` holds the versions and hashes of CachyOS's packages and of the NVIDIA driver, and
`./update.sh` rewrites it for CachyOS's newest EAC packages:

- It waits until the kernel, its headers and `nvidia-open` share a version, since CachyOS builds
  them together.
- It also updates CachyOS's signed systemd-boot and `cachyos-eac-signing-key`. When the signing
  key package changes, the pull request warns that a new CA inside it would have to be enrolled
  on every host before `eac-boot` works again.
- Every new CachyOS package has to carry a valid signature from CachyOS's key, fetched from
  keys.openpgp.org by its fingerprint.
- The NVIDIA driver follows the `nvidia-utils` version that `nvidia-open` depends on, and its
  four hashes come along when it changes. Its sources come from NVIDIA and GitHub with no
  signature to check, so those hashes only pin what the first download got. A mismatched NVIDIA
  version fails the build.

`eac-status` is pinned on its own, in `cachyos.nix`, and updated by hand.

`.github/workflows/update.yml` runs `update.sh` every day and opens or updates a pull request on
the `cachyos-update/auto` branch. Before merging, check that out, run `./ci.sh` and comment its
summary on the pull request, as the notice there asks. The workflow opens the pull request with a
`PAT` secret, a token with contents and pull request write access to this repository, because pull
requests opened with GitHub's own token don't trigger the checks. Without the secret, the workflow
fails.

---

## Testing

`./ci.sh` runs every check in `.github/workflows/check.yml` and ends with a summary to paste into
pull requests. GitHub runs the `check` job on pushes to `main` and on pull requests. The `vm` job
is turned off there for now, so the VM tests only run through `./ci.sh`, on a machine with KVM.

`./ci.sh` runs as you. Before running it on someone else's pull request, read what the pull
request changes in `ci.sh` itself. `./ci.sh` stops to show changes to `check.yml` and
`tests/flake.lock`, which decide what it runs, but a changed `ci.sh` can skip that.

| Check | Job | What it covers |
| --- | --- | --- |
| lint | `check` | statix, deadnix, shellcheck and `reuse lint` |
| flake check | `check` | Both flakes evaluate, including the VM tests, without building them |
| policy | `check` | A compliant host evaluates without warnings and with systemd-boot's editor off. Lanzaboote without key enrollment, contradicting kernel parameters and the wrong NVIDIA modules or driver each fail with their message. The editor, kernel patches and an out-of-tree module each warn, and `eac.silencedWarnings` silences them. Kernel patches picked by kernel version still let the EAC system evaluate. `eac.autoEnrollKeys.allowPcr7Change` reaches `eac-setup` |
| eac kernel vm test | `vm` | Boots a minimal EAC system in QEMU, straight from its kernel without Secure Boot, and checks the command line, lockdown, signed modules, the LSMs, kexec, the TPM, the IOMMU and the boot warning |
| secure boot vm test | `vm` | In QEMU with Secure Boot and a TPM, Lanzaboote generates and enrolls its keys, `eac.autoEnrollKeys` adds the CachyOS EAC CA, `eac-boot` reboots through CachyOS's signed systemd-boot, the initrd secrets arrive, and `eac-status` passes |
| eac.default vm test | `vm` | The same machine with `eac.default`: a rebuild makes the EAC system the default boot, it boots straight into it, `eac-status` passes, and a rebuild without the option restores the regular boot |
| removal vm test | `vm` | The same machine runs the commands under [Removing nixos-eac](#removing-nixos-eac), read from this README: `db` is back as it was before `eac-setup`, the firmware entry and CachyOS's loader are gone, and with `eac.enable` off it boots through Lanzaboote with Secure Boot on |
| pcr 7 vm test | `vm` | The same machine with a LUKS volume whose TPM2 keyslot is sealed to PCR 7: `eac.autoEnrollKeys` refuses to add the CA, and `eac-setup --yes-change-pcr7` adds it |

`tests/` is its own flake, so nixos-eac itself has no inputs.

---

## Known issues

- `eac-status` fails `IOMMU is bypassed by` for the PCIe dummy function an AMD APU shows in place
  of a disabled iGPU. EAC doesn't mind it: full Fortnite matches played with it there.
- Fortnite's Performance rendering mode hangs the NVIDIA GPU while a match loads
  (`Xid 109 ... CTX SWITCH TIMEOUT` in the kernel log). DirectX 12 mode works.
- The EAC system's `boot.kernelPackages` only has the kernel and NVIDIA's driver. A host
  configuration that uses anything else from it, such as `config.boot.kernelPackages.v4l2loopback`,
  doesn't evaluate.

---

## License

MIT © 2026 Jaxxen. See [LICENSE](./LICENSE).
