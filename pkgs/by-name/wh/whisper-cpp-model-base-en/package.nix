{
  lib,
  stdenvNoCC,
  fetchurl,
}:

# Default whisper.cpp model (base, English) so the voice-admiral module
# works out of the box. Override services.voice-admiral.whisperModel for
# another model.
stdenvNoCC.mkDerivation {
  pname = "whisper-cpp-model-base-en";
  version = "1.5.5";

  src = fetchurl {
    url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin";
    hash = "sha256-oDd5yG3zMjB19eeWyyzlAp8A7Ihp7uP9+4l6/jbG0AI=";
  };

  phases = [ "installPhase" ];
  installPhase = ''
    mkdir -p $out/share/whisper-cpp/models
    cp "$src" $out/share/whisper-cpp/models/ggml-base.en.bin
  '';

  meta = {
    description = "whisper.cpp base English ggml model";
    homepage = "https://huggingface.co/ggerganov/whisper.cpp";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
