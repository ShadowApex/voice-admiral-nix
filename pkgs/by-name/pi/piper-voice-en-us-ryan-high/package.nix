{
  lib,
  stdenvNoCC,
  fetchurl,
}:

let
  revision = "b35e8d70c72a6e090b48d2886a80bce91d8a9593";
  base = "https://huggingface.co/rhasspy/piper-voices/resolve/${revision}/en/en_US/ryan/high/";

  model = fetchurl {
    url = base + "en_US-ryan-high.onnx";
    hash = "sha256-s5kNdgbhg+yNv7pwpGBwdPFi3hoMQS4BgNH/YLsVTso=";
  };

  # Piper reads the voice config from `<model>.json` next to the model, so
  # both files keep their upstream names.
  config = fetchurl {
    url = base + "en_US-ryan-high.onnx.json";
    hash = "sha256-xtO5jwgxXLS+vw1J1Q/E/0kbUDxkuUDNPVyihUO0gBE=";
  };

  modelCard = fetchurl {
    url = base + "MODEL_CARD";
    hash = "sha256-fDszfdTpbD8xH0dhGLFdk4Z676S+5UJj4lDEX3WfrQ0=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "piper-voice-en-us-ryan-high";
  version = "1.0.0";

  # No unpack phase; the files are already in the store.
  phases = [ "installPhase" ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/piper-voices" "$out/share/licenses/piper-voice-en-us-ryan-high"
    cp ${model} "$out/share/piper-voices/en_US-ryan-high.onnx"
    cp ${config} "$out/share/piper-voices/en_US-ryan-high.onnx.json"
    cp ${modelCard} "$out/share/licenses/piper-voice-en-us-ryan-high/MODEL_CARD"
    runHook postInstall
  '';

  meta = {
    description = "Piper en_US-ryan-high voice model (high quality, single speaker)";
    homepage = "https://huggingface.co/rhasspy/piper-voices";
    # Trained on Ryan Speech, which is CC BY-NC-SA 4.0.
    license = lib.licenses.cc-by-nc-sa-40;
    platforms = lib.platforms.all;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
