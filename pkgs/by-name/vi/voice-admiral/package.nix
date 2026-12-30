{
  lib,
  runCommand,
  makeWrapper,
  whisper-cpp-vulkan,
  kitten-tts-2-cpp,
  ffmpeg_7,
  alsa-utils,
  sox,
  gawk,
  libnotify,
  pi-coding-agent,
}:

runCommand "voice-admiral"
  {
    nativeBuildInputs = [ makeWrapper ];

    # Everything the script shells out to, so the systemd service does not
    # depend on the user's PATH.
    passthru.runtimeDeps = [
      whisper-cpp-vulkan
      kitten-tts-2-cpp
      ffmpeg_7
      alsa-utils
      sox
      gawk
      libnotify
      pi-coding-agent
    ];

    meta = {
      description = "Whisper + pi + kitten-tts-2-cpp voice assistant loop";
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
      --prefix PATH : ${
        lib.makeBinPath ([
          whisper-cpp-vulkan
          kitten-tts-2-cpp
          ffmpeg_7
          alsa-utils
          sox
          gawk
          libnotify
          pi-coding-agent
        ])
      }
  ''
