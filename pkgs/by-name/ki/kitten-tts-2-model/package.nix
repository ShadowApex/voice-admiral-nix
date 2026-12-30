{
  lib,
  stdenvNoCC,
  fetchurl,
}:

let
  revision = "c93cb7c271baa51d9ae8204d5277988906f235a2";
  base = "https://huggingface.co/KittenML/kitten-tts-2/resolve/${revision}/";

  # Files referenced by the `cpp` manifest in config.json. The C++ runtime
  # validates each file's size against the manifest, so the layout below
  # mirrors the Hugging Face repository and can be passed via --assets.
  config = fetchurl {
    url = base + "config.json";
    hash = "sha256-G57B4P6Ta2IzwPJamEr1Kxhg8XBKetcl8daqoRSlJZk=";
  };
  license = fetchurl {
    url = base + "LICENSE.md";
    hash = "sha256-O+daQsz3FRWxgJTxFqLycaxZkzT+2YDt5wIbRjbQEhI=";
  };
  voices = fetchurl {
    url = base + "cpp/default/voices.json";
    hash = "sha256-IWskMu7R1GFpvP0Zq48VzBaVsxIIJcbbvZtm4Sh1Tug=";
  };
  decoder = fetchurl {
    url = base + "cpp/default/decoder.pt";
    hash = "sha256-xnwacANYaVx4DGRBcyi3T01qcfc2PffNu82mEz1glq4=";
  };
  decoderStudentW4 = fetchurl {
    url = base + "cpp/student_w4/decoder.pt";
    hash = "sha256-R+qAOtRqh/h2wbOwLwXpPa0V5NK1jq/rNIhPUs3sAmg=";
  };
  voicesStudentW4 = fetchurl {
    url = base + "cpp/student_w4/voices.json";
    hash = "sha256-Wqd2hkcaX+37ZFIyK84G2L/eyK8zMpqiT0ULnXGRjYs=";
  };
  gguf = fetchurl {
    url = base + "cpp/model-tq2_1.gguf";
    hash = "sha256-xq1+4dvaP9eis9w7ixaJ9Gh/dht71lCVabVZL1Q1SPc=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "kitten-tts-2-model";
  version = "unstable-2026-10-21";

  # No unpack phase; the files are already in the store.
  phases = [ "installPhase" ];

  # Both decoders from the manifest ship in the output so the runtime can
  # select one with `--decoder default|student_w4`; student_w4 is a smaller,
  # faster distilled S3 decoder.
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/cpp/default" "$out/cpp/student_w4" "$out/share/licenses/kitten-tts-2-model"
    cp ${config} "$out/config.json"
    cp ${gguf} "$out/cpp/model-tq2_1.gguf"
    cp ${decoder} "$out/cpp/default/decoder.pt"
    cp ${voices} "$out/cpp/default/voices.json"
    cp ${decoderStudentW4} "$out/cpp/student_w4/decoder.pt"
    cp ${voicesStudentW4} "$out/cpp/student_w4/voices.json"
    cp ${license} "$out/share/licenses/kitten-tts-2-model/LICENSE.md"
    runHook postInstall
  '';

  # Pass the package's output path as `kitten-tts --assets <dir>`; the
  # directory mirrors the upstream repository layout and needs no network.
  passthru = {
    inherit
      gguf
      decoder
      decoderStudentW4
      voices
      config
      ;
  };

  meta = {
    description = "KittenTTS2 model assets (GGUF, default + student_w4 decoders, voice conditioning)";
    homepage = "https://huggingface.co/KittenML/kitten-tts-2";
    # stellon-labs-community-license, see LICENSE.md in the output
    license = lib.licenses.unfreeRedistributable;
    platforms = lib.platforms.all;
  };
}
