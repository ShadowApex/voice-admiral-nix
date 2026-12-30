{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  ninja,
  pkg-config,
  python3,
  openssl,
  git,
  python3Packages,
}:

let
  version = "2.0.0-unstable-2026-10-21";
  rev = "2b9912e72245f5597c664d2be44a6e7ba0a3f293";

  # Normalizer submodule (gitlink 1988d61c in the upstream repository).
  normalizerSrc = fetchFromGitHub {
    owner = "KittenML";
    repo = "kitten-text-processing";
    rev = "1988d61ca82d51ad11cb4a541ac61e1f46677eb4";
    hash = "sha256-YgLIjS910ldhzaKVXJlP6cxfAY6vFR4i0myU2SJvqIk=";
  };

  # Pre-decompressed grammar data so the binary does not need Python at
  # build time and embeds a store path as its default --data directory.
  grammarData = stdenv.mkDerivation {
    pname = "kitten-tts-2-cpp-grammar";
    inherit version;
    src = normalizerSrc;

    nativeBuildInputs = [ python3 ];

    phases = [ "buildPhase" ];
    buildPhase = ''
      runHook preBuild
      python3 "${normalizerSrc}/tools/export_cpp_data.py" \
        --source "${normalizerSrc}/kitten_text_processing/data" \
        --output "$out"
      runHook postBuild
    '';

    meta.license = lib.licenses.mit;
  };

  torch = python3Packages.torch;
  torchCmake = "${torch}/lib/${python3.libPrefix}/site-packages/torch/share/cmake";
in
stdenv.mkDerivation {
  pname = "kitten-tts-2-cpp";
  inherit version;

  src = fetchFromGitHub {
    owner = "KittenML";
    repo = "kitten-tts-2-cpp";
    inherit rev;
    hash = "sha256-DwRnG51fXc3cvcL7FgSbVPzPVgxOJqfCBZKukd4cwbg=";
  };

  postUnpack = ''
    cp -r --no-preserve=mode "${normalizerSrc}/." "$sourceRoot/vendor/kitten-text-processing/"
  '';

  nativeBuildInputs = [
    cmake
    ninja
    pkg-config
    python3
    git
  ];

  buildInputs = [
    openssl
    torch
  ];

  cmakeFlags = [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DBUILD_SHARED_LIBS=OFF"
    "-DCMAKE_CXX_STANDARD=20"
    "-DCMAKE_CXX_STANDARD_REQUIRED=ON"
    "-DGGML_CUDA=OFF"
    "-DGGML_METAL=OFF"
    "-DLLAMA_BUILD_KITTEN_TTS=ON"
    "-DLLAMA_BUILD_SERVER=OFF"
    "-DLLAMA_BUILD_TESTS=OFF"
    "-DLLAMA_BUILD_EXAMPLES=OFF"
    "-DKITTEN_DATA_DIR=${grammarData}"
    "-DCMAKE_PREFIX_PATH=${torchCmake}"
  ];

  # Only build the kitten-tts CLI, not the rest of the llama.cpp tools.
  buildPhase = ''
    runHook preBuild
    cmake --build . --target kitten-tts -j $NIX_BUILD_CORES
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    local exe=bin/kitten-tts
    [ -f "$exe" ] || exe=build/bin/kitten-tts
    install -Dm755 "$exe" "$out/bin/kitten-tts"
    mkdir -p "$out/share/licenses/kitten-tts-2-cpp"
    cp "$src/LICENSE" "$out/share/licenses/kitten-tts-2-cpp/LICENSE"
    cp "$src/tools/kitten-tts/LICENSE-KITTENTTS" "$out/share/licenses/kitten-tts-2-cpp/LICENSE-KITTENTTS"
    runHook postInstall
  '';

  installCheckPhase = ''
    runHook preCheck
    "$out/bin/kitten-tts" --help > /dev/null
    runHook postCheck
  '';

  passthru = {
    inherit grammarData;
    # Model assets (GGUF + TorchScript decoder + voice conditioning) are
    # fetched separately; see pkgs/by-name/ki/kitten-tts-2-model.
    updateScript = null;
  };

  meta = {
    description = "CPU-focused C++ inference for KittenTTS2 speech synthesis";
    homepage = "https://github.com/KittenML/kitten-tts-2-cpp";
    license = with lib.licenses; [ asl20 mit ];
    mainProgram = "kitten-tts";
    platforms = lib.platforms.linux;
  };
}
