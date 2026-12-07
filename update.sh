#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 Jaxxen

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

if [ -z "${NIXOS_EAC_UPDATE_SHELL:-}" ]; then
  NIXOS_EAC_UPDATE_SHELL=1 exec nix shell --inputs-from ./tests \
    nixpkgs#coreutils nixpkgs#curl nixpkgs#gnugrep nixpkgs#gnupg nixpkgs#gnused \
    nixpkgs#gnutar nixpkgs#jq nixpkgs#zstd \
    -c "$PWD/update.sh" "$@"
fi

mirror=https://mirror.cachyos.org/repo/x86_64/cachyos
fingerprint=882DCFE48E2051D48E2562ABF3B607488DB35A47

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

listing=$(curl -fsSL "$mirror/")

newest() {
  grep -oE "$1-[0-9][^\"<>/]*-$2\.pkg\.tar\.zst" <<<"$listing" \
    | sed -E "s/^$1-//; s/-$2\.pkg\.tar\.zst$//" | sort -uV | tail -n1 || true
}

kernel=$(newest linux-cachyos-eac x86_64)
headers=$(newest linux-cachyos-eac-headers x86_64)
nvidia_open=$(newest linux-cachyos-eac-nvidia-open x86_64)
boot=$(newest systemd-boot-cachyos-signed x86_64)
key=$(newest cachyos-eac-signing-key any)

if [ -z "$kernel" ] || [ -z "$boot" ] || [ -z "$key" ]; then
  echo "Couldn't find CachyOS's EAC packages on $mirror" >&2
  exit 1
fi
if [ "$headers" != "$kernel" ] || [ "$nvidia_open" != "$kernel" ]; then
  echo "linux-cachyos-eac is $kernel, but its headers are $headers and nvidia-open is $nvidia_open. Waiting for the set."
  exit 0
fi

current=$(nix eval --json --file pins.nix)
cur() {
  jq -r "$1" <<<"$current"
}

if [ "$kernel" = "$(cur .kernel.version)" ] && [ "$boot" = "$(cur .systemdBoot.version)" ] \
   && [ "$key" = "$(cur .signingKey.version)" ]; then
  echo "pins.nix is up to date."
  exit 0
fi

export GNUPGHOME="$tmp/gnupg"
mkdir -m 700 "$GNUPGHOME"
curl -fsSL "https://keys.openpgp.org/vks/v1/by-fingerprint/$fingerprint" | gpg --batch --quiet --import
gpg --batch --quiet --list-keys "$fingerprint" >/dev/null

# Downloads $1 from the mirror, checks it against CachyOS's key and prints its hash
fetch() {
  local status
  curl -fsSL -o "$tmp/$1" "$mirror/$1"
  curl -fsSL -o "$tmp/$1.sig" "$mirror/$1.sig"
  # gpg exits 0 even for a revoked or expired key, so only GOODSIG, which excludes those, counts,
  # and VALIDSIG has to end in the pinned primary key's fingerprint
  status=$(gpg --batch --trust-model always --status-fd 1 --verify "$tmp/$1.sig" "$tmp/$1" 2>/dev/null || true)
  if ! grep -q '^\[GNUPG:\] GOODSIG ' <<<"$status" \
     || ! grep -qE "^\[GNUPG:\] VALIDSIG .* $fingerprint\$" <<<"$status"; then
    echo "$1 doesn't carry a good signature from CachyOS's key" >&2
    exit 1
  fi
  nix hash path --mode flat --algo sha256 "$tmp/$1"
}

changes=()

kernel_hash=$(cur .kernel.hash)
headers_hash=$(cur .kernel.headersHash)
nvidia_open_hash=$(cur .kernel.nvidiaOpenHash)
nvidia=$(cur .nvidia.version)
if [ "$kernel" != "$(cur .kernel.version)" ]; then
  kernel_hash=$(fetch "linux-cachyos-eac-$kernel-x86_64.pkg.tar.zst")
  headers_hash=$(fetch "linux-cachyos-eac-headers-$kernel-x86_64.pkg.tar.zst")
  nvidia_open_hash=$(fetch "linux-cachyos-eac-nvidia-open-$kernel-x86_64.pkg.tar.zst")
  nvidia=$(zstd -dc "$tmp/linux-cachyos-eac-nvidia-open-$kernel-x86_64.pkg.tar.zst" \
    | tar -xO .PKGINFO | sed -n 's/^depend = nvidia-utils=//p')
  if [ -z "$nvidia" ]; then
    echo "linux-cachyos-eac-nvidia-open $kernel doesn't say which nvidia-utils it needs" >&2
    exit 1
  fi
  changes+=("linux-cachyos-eac: $(cur .kernel.version) → $kernel")
fi

nvidia_run=$(cur .nvidia.sha256_64bit)
nvidia_open_src=$(cur .nvidia.openSha256)
nvidia_settings=$(cur .nvidia.settingsSha256)
nvidia_persistenced=$(cur .nvidia.persistencedSha256)
if [ "$nvidia" != "$(cur .nvidia.version)" ]; then
  nvidia_run=$(nix store prefetch-file --json \
    "https://download.nvidia.com/XFree86/Linux-x86_64/$nvidia/NVIDIA-Linux-x86_64-$nvidia.run" | jq -r .hash)
  nvidia_open_src=$(nix flake prefetch --json "github:NVIDIA/open-gpu-kernel-modules/$nvidia" | jq -r .hash)
  nvidia_settings=$(nix flake prefetch --json "github:NVIDIA/nvidia-settings/$nvidia" | jq -r .hash)
  nvidia_persistenced=$(nix flake prefetch --json "github:NVIDIA/nvidia-persistenced/$nvidia" | jq -r .hash)
  changes+=("NVIDIA driver: $(cur .nvidia.version) → $nvidia")
fi

boot_hash=$(cur .systemdBoot.hash)
if [ "$boot" != "$(cur .systemdBoot.version)" ]; then
  boot_hash=$(fetch "systemd-boot-cachyos-signed-$boot-x86_64.pkg.tar.zst")
  changes+=("systemd-boot-cachyos-signed: $(cur .systemdBoot.version) → $boot")
fi

key_hash=$(cur .signingKey.hash)
if [ "$key" != "$(cur .signingKey.version)" ]; then
  key_hash=$(fetch "cachyos-eac-signing-key-$key-any.pkg.tar.zst")
  changes+=("cachyos-eac-signing-key: $(cur .signingKey.version) → $key")
fi

{
  sed '/^{/,$d' pins.nix
  cat <<EOF
{
  kernel = {
    version = "$kernel";
    hash = "$kernel_hash";
    headersHash = "$headers_hash";
    nvidiaOpenHash = "$nvidia_open_hash";
  };
  nvidia = {
    version = "$nvidia";
    sha256_64bit = "$nvidia_run";
    openSha256 = "$nvidia_open_src";
    settingsSha256 = "$nvidia_settings";
    persistencedSha256 = "$nvidia_persistenced";
  };
  systemdBoot = {
    version = "$boot";
    hash = "$boot_hash";
  };
  signingKey = {
    version = "$key";
    hash = "$key_hash";
  };
}
EOF
} >"$tmp/pins.nix"
mv "$tmp/pins.nix" pins.nix

if [ "$kernel" != "$(cur .kernel.version)" ]; then
  title="cachyos: update linux-cachyos-eac to $kernel"
elif [ "$boot" != "$(cur .systemdBoot.version)" ]; then
  title="cachyos: update systemd-boot-cachyos-signed to $boot"
else
  title="cachyos: update cachyos-eac-signing-key to $key"
fi

body=$(
  echo "Updates CachyOS's EAC packages in \`pins.nix\`:"
  echo
  printf -- '- %s\n' "${changes[@]}"
  echo
  echo "Every new CachyOS package carries a good signature from CachyOS's key ($fingerprint)."
  if [ "$key" != "$(cur .signingKey.version)" ]; then
    echo
    echo "> [!WARNING]"
    echo "> The CachyOS EAC CA package changed. If the certificate inside changed too, every host has to enroll"
    echo "> it before eac-boot works again: eac.autoEnrollKeys does it on the next boot, otherwise run eac-setup."
  fi
  echo
  echo "<!-- nixos-eac: ci.sh notice -->"
  echo "> [!IMPORTANT]"
  echo "> GitHub runs the lint, flake and policy checks, but not the VM tests yet. Run \`./ci.sh\` on a"
  echo "> machine with KVM and paste the summary it prints at the end into this pull request."
)

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "title=$title"
    echo "body<<NIXOS_EAC_EOF"
    echo "$body"
    echo "NIXOS_EAC_EOF"
  } >>"$GITHUB_OUTPUT"
fi
echo "$title"
echo
echo "$body"
