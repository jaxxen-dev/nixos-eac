/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
*/

{
  description = "Easy Anti-Cheat Linux v2 compliance for NixOS";

  outputs = _: {
    nixosModules.default = ./module.nix;
  };
}
