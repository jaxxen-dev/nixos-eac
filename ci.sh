#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 Jaxxen

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

ref=origin/main
workflow=.github/workflows/check.yml

if git rev-parse --verify --quiet "$ref" >/dev/null \
   && ! git diff --quiet "$ref" -- "$workflow" tests/flake.lock; then
  echo "⚠  These changed since $ref, and they decide what this script runs as $(whoami):"
  echo "----------------------------------------"
  git --no-pager diff "$ref" -- "$workflow" tests/flake.lock
  echo "----------------------------------------"
  [ -t 0 ] || { echo "refusing to run a changed workflow or tests/flake.lock non-interactively."; exit 1; }
  read -rp "Proceed? [y/N] " reply
  [ "$reply" = y ] || [ "$reply" = Y ] || { echo "aborted."; exit 1; }
fi

names=()
runs=()
eval "$(nix run --inputs-from ./tests nixpkgs#yq -- -r \
  '.jobs[].steps[] | select(.run) | "names+=(\(.name | @sh)); runs+=(\(.run | @sh))"' \
  "$workflow")"

duration() {
  if [ "$1" -ge 60 ]; then
    printf '%dm %02ds' $(($1 / 60)) $(($1 % 60))
  else
    printf '%ds' "$1"
  fi
}

results=()
width=0
for name in "${names[@]}"; do
  [ "${#name}" -gt "$width" ] && width=${#name}
done
failed=0
for i in "${!runs[@]}"; do
  echo
  echo "» ${names[i]}"
  start=$SECONDS
  if bash -euo pipefail -c "${runs[i]}"; then
    mark=✓
  else
    mark=✗
    failed=$((failed + 1))
  fi
  results+=("$(printf '%s %-*s  %s' "$mark" "$width" "${names[i]}" "$(duration $((SECONDS - start)))")")
done

commit=$(git rev-parse --short HEAD 2>/dev/null || echo none)
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  commit+=" (with uncommitted changes)"
fi

echo
echo '```txt'
echo "nixos-eac ci.sh"
echo "commit  $commit"
echo "nix     $(nix --version 2>/dev/null | sed 's/^nix (Nix) //')"
echo "kernel  $(uname -r)"
echo
printf '%s\n' "${results[@]}"
echo
if [ "$failed" -eq 0 ]; then
  echo "passed"
else
  echo "failed: $failed of ${#runs[@]} steps"
fi
echo '```'

[ "$failed" -eq 0 ]
