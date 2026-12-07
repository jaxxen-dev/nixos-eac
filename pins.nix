/*
  SPDX-License-Identifier: MIT
  Copyright (C) 2026 Jaxxen
*/

{
  kernel = {
    version = "7.3.7-3";
    hash = "sha256-HwFpVfMGTW0ui8KSYP62ps7hXAXOqGVqk1t1kNNNTMM=";
    headersHash = "sha256-ti47O9YNXcJ2No9Z6FB6GKnHRYm3Id+Hf8iPH+nbyF8=";
    nvidiaOpenHash = "sha256-3/l5p9AWC3tlnOW2xQ3ph7cXsAZ+ZGPOTxk/2hcqjfA=";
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
