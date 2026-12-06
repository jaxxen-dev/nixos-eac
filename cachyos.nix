/* SPDX-License-Identifier: MIT
 * Copyright (C) 2026 Jaxxen
 */

{ lib, pkgs }:
let
  kernelVersion = "7.3.7-3";
  modDirVersion = "${kernelVersion}-cachyos-eac";
  nvidiaVersion = "620.85.02";

  # CachyOS's mirror only keeps the newest build; older ones move to the archive.
  fetchCachyOS =
    name: hash:
    pkgs.fetchurl {
      urls = [
        "https://mirror.cachyos.org/repo/x86_64/cachyos/${name}"
        "https://archive.cachyos.org/archive/cachyos/${name}"
      ];
      inherit hash;
    };

  ca = pkgs.runCommand "cachyos-eac-ca" { nativeBuildInputs = [ pkgs.zstd ]; } ''
    tar --zstd -xf ${fetchCachyOS "cachyos-eac-signing-key-1-2-any.pkg.tar.zst" "sha256-qnr47+0KwggYoPxCMiFQckI3arqzJJusQVJN3ztLxI0="}
    install -Dm644 -t $out usr/share/cachyos-eac/cachyos-eac-ca.{crt,der}
  '';

  signedByCachyOS = ''
    signed_by_cachyos() {
      sbverify --cert ${ca}/cachyos-eac-ca.crt "$1" >/dev/null 2>&1 &&
        [ "$(sbverify --list "$1" 2>/dev/null | grep -c '^signature')" -eq 1 ]
    }
  '';

  systemdBoot =
    pkgs.runCommand "systemd-boot-cachyos-signed"
      {
        nativeBuildInputs = [
          pkgs.zstd
          pkgs.sbsigntool
        ];
      }
      ''
        tar --zstd -xf ${fetchCachyOS "systemd-boot-cachyos-signed-262.2_1-1-x86_64.pkg.tar.zst" "sha256-VVOov5qZydkkFEFOmRT7A1YIrr8AnDea8NNnJXqt/KY="}
        ${signedByCachyOS}
        signed_by_cachyos usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed
        install -Dm644 usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed $out/systemd-bootx64.efi
      '';

  # The options NixOS asks about; configfile checks them against the kernel's .config
  kconfig = {
    MODULES = "y";
    IP_NF_MATCH_RPFILTER = "m";
  };

  kernel = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "linux-cachyos-eac";
    version = kernelVersion;
    src = fetchCachyOS "linux-cachyos-eac-${kernelVersion}-x86_64.pkg.tar.zst" "sha256-HwFpVfMGTW0ui8KSYP62ps7hXAXOqGVqk1t1kNNNTMM=";
    nativeBuildInputs = [
      pkgs.zstd
      pkgs.kmod
      pkgs.sbsigntool
    ];
    buildCommand = ''
      tar --zstd -xf $src
      ${signedByCachyOS}
      signed_by_cachyos usr/lib/modules/${modDirVersion}/vmlinuz
      mkdir -p $out/lib/modules
      cp -a usr/lib/modules/${modDirVersion} $out/lib/modules/
      depmod -b $out ${modDirVersion}
      touch $out/lib/modules/${modDirVersion}/modules.cer
      ln -s lib/modules/${modDirVersion}/vmlinuz $out/bzImage
    '';
    passthru = {
      inherit modDirVersion;
      target = "bzImage";
      kernelOlder = lib.versionOlder finalAttrs.version;
      kernelAtLeast = lib.versionAtLeast finalAttrs.version;
      buildDTBs = false;
      configfile =
        pkgs.runCommand "linux-cachyos-eac-${kernelVersion}-config" { nativeBuildInputs = [ pkgs.zstd ]; }
          ''
            tar --zstd -xOf ${fetchCachyOS "linux-cachyos-eac-headers-${kernelVersion}-x86_64.pkg.tar.zst" "sha256-ti47O9YNXcJ2No9Z6FB6GKnHRYm3Id+Hf8iPH+nbyF8="} \
              --wildcards '*/build/.config' >$out
            ${lib.concatMapAttrsStringSep "\n" (k: v: "grep -qx CONFIG_${k}=${v} $out") kconfig}
          '';
      config = {
        isSet = option: kconfig ? ${option};
        isYes = option: (kconfig.${option} or null) == "y";
        isEnabled = option: lib.elem (kconfig.${option} or null) [
          "y"
          "m"
        ];
      };
      features = {
        efiBootStub = true;
        ia32Emulation = true;
        netfilterRPFilter = true;
      };
      override =
        f:
        let
          args = if lib.isFunction f then f { } else f;
        in
        lib.throwIf ((args.kernelPatches or [ ]) != [ ])
          "linux-cachyos-eac is CachyOS's signed build; patching it means rebuilding it, which EAC rejects."
          finalAttrs.finalPackage;
    };
    meta.license = lib.licenses.gpl2Only;
  });

  nvidiaModules =
    pkgs.runCommand "linux-cachyos-eac-nvidia-open-${kernelVersion}"
      {
        nativeBuildInputs = [
          pkgs.zstd
          pkgs.kmod
        ];
      }
      ''
        tar --zstd -xf ${fetchCachyOS "linux-cachyos-eac-nvidia-open-${kernelVersion}-x86_64.pkg.tar.zst" "sha256-3/l5p9AWC3tlnOW2xQ3ph7cXsAZ+ZGPOTxk/2hcqjfA="}
        dir=usr/lib/modules/${modDirVersion}/extramodules
        version=$(modinfo -F version $dir/nvidia.ko.zst)
        if [ "$version" != ${nvidiaVersion} ]; then
          echo "CachyOS's nvidia.ko is $version, nvidiaVersion is ${nvidiaVersion}" >&2
          exit 1
        fi
        mkdir -p $out/lib/modules/${modDirVersion}
        cp -a $dir $out/lib/modules/${modDirVersion}/
        # nixpkgs' module aggregator concatenates a .ko.cer per external module
        for m in $out/lib/modules/${modDirVersion}/extramodules/*.ko.zst; do
          touch "''${m%.zst}.cer"
        done
      '';

  nvidia =
    (pkgs.linuxPackages.nvidiaPackages.mkDriver {
      version = nvidiaVersion;
      sha256_64bit = "sha256-fk2KHmkMo9S5vVZQ0ZRQuGTvlw600Kizp038uEOV5TQ=";
      openSha256 = "sha256-pMAfJikevW482raBJdRBfqMwP9tJemA2znTVJRumPCo=";
      settingsSha256 = "sha256-FNI2CPrH4Bwde4lHH4jiR8veuZLkz9mzJqnYfRRkMws=";
      persistencedSha256 = "sha256-VpnStvOPKS7teaUY3enObBuDSaS4F1p71ZyXBV8T8as=";
    }).overrideAttrs
      (old: {
        passthru = old.passthru // {
          open = nvidiaModules;
        };
      });

  linuxPackages = lib.makeExtensible (_: {
    inherit kernel;
    inherit (pkgs) stdenv;
    inherit (kernel) kernelOlder kernelAtLeast;
    # The only NVIDIA driver this kernel can use is the one matching the signed modules
    nvidiaPackages = {
      stable = nvidia;
      production = nvidia;
      latest = nvidia;
    };
  });

  eacStatus = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/CachyOS/CachyOS-Settings/a34509d12702545b5b4c9422f7da108f4173fa83/usr/bin/eac-status";
    hash = "sha256-Le1O7uu0VkMkOzCEA3BjjPuG+LAoNa8uHxaYX5R/B+M=";
  };
in
{
  inherit
    nvidiaVersion
    ca
    signedByCachyOS
    systemdBoot
    kernel
    nvidiaModules
    linuxPackages
    eacStatus
    ;
}
