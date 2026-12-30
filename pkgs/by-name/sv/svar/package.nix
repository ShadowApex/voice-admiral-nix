{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  pkg-config,
  alsa-lib,
  libsndfile,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "svar";
  version = "2.0.0";

  src = fetchFromGitHub {
    owner = "arkq";
    repo = "svar";
    rev = "v${finalAttrs.version}";
    hash = "sha256-xlcCMWUy0jcWg7qbwyLa+e2Ohk5jStSsbqMas6kyP6I=";
  };

  nativeBuildInputs = [
    cmake
    pkg-config
  ];

  buildInputs = [
    alsa-lib
    libsndfile
  ];

  # Voice-activated recording to 16-bit PCM wav is all voice-admiral needs;
  # the other backends and output formats pull in more libraries.
  cmakeFlags = [
    (lib.cmakeBool "ENABLE_ALSA" true)
    (lib.cmakeBool "ENABLE_SNDFILE" true)
  ];

  installCheckPhase = ''
    runHook preCheck
    "$out/bin/svar" --help > /dev/null
    runHook postCheck
  '';

  meta = {
    description = "Simple voice activated recorder (VOR)";
    homepage = "https://github.com/arkq/svar";
    changelog = "https://github.com/arkq/svar/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    mainProgram = "svar";
    platforms = lib.platforms.linux;
  };
})
