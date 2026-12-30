{
  lib,
  runCommand,
  makeWrapper,
  whisper-cpp-vulkan,
  piper-tts,
  kitten-tts-2-cpp,
  ffmpeg_7,
  alsa-utils,
  svar,
  gawk,
  libnotify,
  pi-coding-agent,
}:

let
  # Everything the script shells out to, so the systemd service does not
  # depend on the user's PATH.
  runtimeDeps = [
    whisper-cpp-vulkan
    piper-tts
    kitten-tts-2-cpp
    ffmpeg_7
    alsa-utils
    svar
    gawk
    libnotify
    pi-coding-agent
  ];
in
runCommand "voice-admiral"
  {
    nativeBuildInputs = [ makeWrapper ];

    passthru.runtimeDeps = runtimeDeps;

    meta = {
      description = "Whisper + pi + Piper/KittenTTS voice assistant loop";
      mainProgram = "voice-admiral";
      license = lib.licenses.gpl3Plus;
      platforms = lib.platforms.linux;
    };
  }
  ''
    mkdir -p $out/lib/voice-admiral $out/bin
    install -m0755 ${./voice-admiral.sh} $out/lib/voice-admiral/voice-admiral.sh
    patchShebangs --host $out/lib/voice-admiral/voice-admiral.sh
    makeWrapper $out/lib/voice-admiral/voice-admiral.sh $out/bin/voice-admiral \
      --prefix PATH : ${lib.makeBinPath runtimeDeps}
  ''
