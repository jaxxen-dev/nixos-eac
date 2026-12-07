<!-- SPDX-License-Identifier: MIT
  -- Copyright (C) 2026 Jaxxen
  -->

# AGENTS.md

Rules for any agent working in this repository, assuming no prior context. Read
this file completely before taking any action.

## What this repository is

A NixOS module for Easy Anti-Cheat Linux v2 compliance. From the host's own
configuration, it builds a second system that runs CachyOS's signed EAC kernel
and boots it through CachyOS's signed systemd-boot, next to the host's
Lanzaboote boot. It also fails the build on configurations that would break
EAC's requirements.

- `module.nix`: the options, `eac-setup`, `eac-boot`, `eac-status`, the hook
  around Lanzaboote's bootloader install, and the host's checks.
- `eac-system.nix`: what the EAC system changes, and its checks.
- `cachyos.nix`: CachyOS's packages, unpacked as-is, with the kernel's and
  systemd-boot's signatures checked against the CachyOS EAC CA, and the pinned
  `eac-status`.
- `pins.nix`: their versions and hashes, written by `update.sh`.
- `tests/`: a flake of its own, with the policy check and the VM tests, so the
  module flake has no inputs.

`README.md` is the user documentation. A change in behavior updates it in the
same commit.

## Design

nixos-eac fails the build on whatever it can tell breaks EAC compliance. Beyond
what EAC needs, it never weakens the system: it warns about security gaps it can
see, and hardens its own changes as far as EAC allows. For example, it
turns systemd-boot's editor off by default, because the EAC entry can't refuse
an edited command line the way Lanzaboote's entries do. Every warning has a name
in `eac.silencedWarnings` that silences it, a case in the policy test, and an
entry in the README's policy section.

## Code

- CachyOS's kernel, NVIDIA modules and systemd-boot are used exactly as CachyOS
  signed them. Never patch, rebuild or re-sign them: that drops the signature
  EAC checks.
- nixos-eac doesn't package Epic's EAC service. The game installs it into
  `/usr`, where a system that rolls back `/` wipes it on every boot, and that
  is intended.
- `update.sh` writes `pins.nix` from a heredoc that is already nixfmt-clean;
  keep it that way. `eac-status` is pinned in `cachyos.nix` and updated by
  hand.
- Comments are minimal: `README.md` is the documentation.
- Nix files are formatted with nixfmt. statix, deadnix, shellcheck on `ci.sh`
  and `update.sh`, and `reuse lint` pass.

## Nix

Unstaged files are invisible to a git flake: stage first, or use `path:`
references. The tests flake reaches the module through `path:..`, so refer to
it as `path:.?dir=tests`, as in
`nix build 'path:.?dir=tests#checks.x86_64-linux.policy'`. `path:./tests`
copies only `tests/`, and its `path:..` input then points outside the
repository.

The module flake has no inputs, so run `nix run nixpkgs#…` and
`nix shell nixpkgs#…` with `--inputs-from ./tests` to use the nixpkgs the tests
pin.

## Tests

`./ci.sh` runs every step of `.github/workflows/check.yml` and ends with a
summary for pull requests. GitHub only runs the `check` job: the `vm` job is off
there, so the VM tests run through `./ci.sh` on a machine with KVM. When
`check.yml` or `tests/flake.lock` differs from `origin/main`, `./ci.sh` shows
the diff and asks before running anything, and without a terminal it refuses;
run the steps by hand then. Run it, or the steps a change touches, before
proposing a commit. `./ci.sh` runs as the operator, so on someone else's pull
request, read its changes to `ci.sh` first: a changed `ci.sh` can skip that
check.

The removal VM test runs the first `bash` block under `## Removing nixos-eac` in
`README.md`, read when the test evaluates. Keep that heading and block: a change
to them is a change to the test.

## Real machines

**Never run anything that changes firmware variables, the ESP or the boot on a
real machine yourself**: `eac-setup`, `eac-boot`, `sbctl enroll-keys`,
`efibootmgr` and `bootctl` writes, rebuilds and reboots. Give those commands to
the operator to run, in a block they can paste, and explain fully, outside the
block, what each one will do and why. Agents run them only in the VM tests.

## Writing

- American English.
- "EAC compliance", not "EAC compatibility". The one exception is the README's
  opening, which says nixos-eac makes a NixOS system compatible with games like
  Fortnite.
- Lanzaboote is capitalized in prose. polkit, sbctl and nix-ld stay lowercase.
- Claims match the code and the tests. Say plainly what hasn't been tested, and
  keep the README's caveats current.

## Commits

**Never commit, push, tag, or open a pull request without an explicit OK from
the user. Never infer permission from context, from a plan, or from a prior
OK.**

**Never run `git commit` at all; the user runs it.** Commits are signed with the
user's own keys, so anything you create is unsigned. The same holds for anything
that creates or rewrites a signed object: `git commit --amend`, `git tag -s`,
`git rebase`, `git cherry-pick`, `git merge`.

Propose a commit in a `txt` block the user can paste:

```txt
scope[(sub[, sub]...)][, scope...][!]: imperative lowercase summary

<description>

Co-authored-by: Claude <noreply@anthropic.com>
```

Scopes: `module` for `module.nix` and `eac-system.nix`; `cachyos` for
`cachyos.nix`, `pins.nix` and `update.sh`; `tests` for `tests/`; `ci` for
`.github/` and `ci.sh`; `flake` for `flake.nix`; `reuse` for `REUSE.toml` and
`LICENSE`; `readme` and `agents` for the root documents; `all` for a commit that
touches the whole repository. A scope appears at most once in each form, and `!`
before the colon marks a breaking change. Before proposing, check that every
staged file starts with its SPDX block or is annotated in `REUSE.toml`.

AI-assisted commits end with exactly one trailer, and no session links.

## Licensing

MIT, `Copyright (C) 2026 Jaxxen`. Every file starts with an SPDX block in its
language's comment syntax, followed by one blank line; a shebang stays on line 1
with the block after it. In `.nix` files the block takes nixfmt's layout, since
nixfmt rewrites any other:

```nix
/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
*/
```

`LICENSE` and `tests/flake.lock` can't carry a block, so `REUSE.toml` annotates
them. `LICENSE` holds the license text, and `LICENSES/MIT.txt`, where REUSE
looks for it, is a symlink to it. Keep that direction: GitHub reads a symlinked
`LICENSE` as its target path and stops detecting the license. Confirm with the
user before adding or changing any SPDX block or annotation.

## Hosting

`github.com/jaxxen-dev/nixos-eac` is canonical. Every hosting step, from pushing
to pull requests, their comments and the repository's secrets, is
outward-facing and is confirmed with the user first.
