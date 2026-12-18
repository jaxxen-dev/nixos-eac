/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
*/

{
  kernel = {
    version = "7.3.9-1";
    hash = "sha256-JaghjkGuXOTRzRzD6GvsHj2mEIbxEf8udTNBuUBxjHs=";
    headersHash = "sha256-Ox0HmJlqeC9ym6cBy+F0kgIYy1oE5ZSG8ouDdy/Uvow=";
    nvidiaOpenHash = "sha256-dxkaQCSfpNBEEHbJ/JqpIvf8Daun8lU8y2XF8hmeSUw=";
  };
  nvidia = {
    version = "620.85.02";
    sha256_64bit = "sha256-fk2KHmkMo9S5vVZQ0ZRQuGTvlw600Kizp038uEOV5TQ=";
    openSha256 = "sha256-pMAfJikevW482raBJdRBfqMwP9tJemA2znTVJRumPCo=";
    settingsSha256 = "sha256-FNI2CPrH4Bwde4lHH4jiR8veuZLkz9mzJqnYfRRkMws=";
    persistencedSha256 = "sha256-VpnStvOPKS7teaUY3enObBuDSaS4F1p71ZyXBV8T8as=";
  };
  systemdBoot = {
    version = "262.2_1-1";
    hash = "sha256-VVOov5qZydkkFEFOmRT7A1YIrr8AnDea8NNnJXqt/KY=";
  };
  signingKey = {
    version = "1-2";
    hash = "sha256-qnr47+0KwggYoPxCMiFQckI3arqzJJusQVJN3ztLxI0=";
  };
}
