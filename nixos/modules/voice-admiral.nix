{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.voice-admiral;
  optionPath = [
    "services"
    "voice-admiral"
  ];

  # The KittenTTS knobs moved from the top level into the `kitten` set.
  kittenOption =
    old: new:
    lib.mkRenamedOptionModule (optionPath ++ [ old ]) (
      optionPath
      ++ [
        "kitten"
        new
      ]
    );
in
{
  imports = [
    (lib.mkRemovedOptionModule (optionPath ++ [ "listenChunk" ])
      "The wake-word phase now records with svar like conversations, so fixed-size arecord chunks no longer exist. Tune wakeSilenceEnd and vadThreshold instead."
    )
    (kittenOption "voice" "voice")
    (kittenOption "preset" "preset")
    (kittenOption "ttsModel" "model")
    (kittenOption "ttsDecoder" "decoder")
    (kittenOption "ttsGrammarData" "grammarData")
  ];

  options.services.voice-admiral = {
    enable = lib.mkEnableOption "Voice Admiral, a whisper.cpp + pi + Piper/KittenTTS voice assistant user service";

    wakePhrase = lib.mkOption {
      type = lib.types.str;
      default = "hey admiral";
      example = "hey mycroft";
      description = "Phrase (case-insensitive substring) that wakes the assistant.";
    };

    sleepPhrase = lib.mkOption {
      type = lib.types.str;
      default = "go to sleep";
      description = "Phrase that ends the conversation and returns to wake-word listening.";
    };

    greeting = lib.mkOption {
      type = lib.types.str;
      default = "How can I help?";
      description = "Spoken when the wake phrase is detected.";
    };

    farewell = lib.mkOption {
      type = lib.types.str;
      default = "Going to sleep.";
      description = "Spoken when the conversation ends.";
    };

    ttsBackend = lib.mkOption {
      type = lib.types.enum [
        "piper"
        "kitten"
      ];
      default = "piper";
      description = ''
        Text-to-speech backend, and so which of the `piper` or `kitten`
        option sets applies. `piper` is nixpkgs's {package:piper-tts} (fast CPU
        synthesis, plain text input); `kitten` uses `kitten-tts-2-cpp`, which
        is slower but supports expression tags such as `[joyful]` and
        `<laugh>`.
      '';
    };

    piper = {
      model = lib.mkOption {
        type = lib.types.path;
        default = "${pkgs.piper-voice-en-us-ryan-high}/share/piper-voices/en_US-ryan-high.onnx";
        defaultText = lib.literalExpression "pkgs.piper-voice-en-us-ryan-high";
        description = "Piper voice model (.onnx); its .onnx.json config must sit next to it.";
      };

      lengthScale = lib.mkOption {
        type = lib.types.number;
        default = 1.0;
        apply = toString;
        description = "Speech duration multiplier; raise it (e.g. 1.2) for slower, lower it for faster speech.";
      };
    };

    kitten = {
      model = lib.mkOption {
        type = lib.types.path;
        default = pkgs.kitten-tts-2-model;
        defaultText = lib.literalExpression "pkgs.kitten-tts-2-model";
        description = "Directory with the KittenTTS2 native assets (passed as --assets).";
      };

      voice = lib.mkOption {
        type = lib.types.str;
        default = "Kiki";
        description = "KittenTTS voice name.";
      };

      preset = lib.mkOption {
        type = lib.types.enum [
          "stable"
          "expressive"
        ];
        default = "expressive";
        description = "KittenTTS sampling preset.";
      };

      decoder = lib.mkOption {
        type = lib.types.enum [
          "default"
          "student_w4"
        ];
        default = "student_w4";
        description = ''
          KittenTTS2 waveform decoder, passed as --decoder. The distilled
          student_w4 decoder is smaller and synthesizes faster than default.
        '';
      };

      grammarData = lib.mkOption {
        type = lib.types.path;
        default = pkgs.kitten-tts-2-cpp.grammarData;
        defaultText = lib.literalExpression "pkgs.kitten-tts-2-cpp.grammarData";
        description = "Prepared kitten-text-processing grammar data (passed as --data).";
      };
    };

    idleTimeout = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 60;
      apply = toString;
      description = "Seconds of silence after which the assistant goes back to sleep.";
    };

    wakeSilenceEnd = lib.mkOption {
      type = lib.types.number;
      default = 1;
      apply = toString;
      description = "Seconds of trailing silence that mark the end of a wake-phrase recording. Keep it short so the greeting is responsive.";
    };

    silenceEnd = lib.mkOption {
      type = lib.types.number;
      default = 2;
      apply = toString;
      description = "Seconds of trailing silence that mark the end of the user's utterance during a conversation.";
    };

    vadThreshold = lib.mkOption {
      type = lib.types.numbers.between (-80.0) (-10.0);
      default = -40;
      apply = toString;
      description = "svar activation threshold in dB RMS (negative, relative to full scale). Lower it (more negative) if room noise keeps the assistant listening; raise it (towards 0) if quiet speech never triggers. Run `svar --sig-meter` to see the live signal level.";
    };

    ttsMaxChars = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 400;
      apply = toString;
      description = "Maximum characters of a pi answer that are spoken (the notification still shows the full text). 0 disables the cap.";
    };

    maxUtterance = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 30;
      apply = toString;
      description = "Hard cap in seconds on a single recording, in the wake-word phase and during a conversation, so a noisy room cannot keep the microphone open forever.";
    };

    bargeIn = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Let the user interrupt the assistant while pi computes an answer and the answer is synthesized, simply by speaking.";
    };

    bargeInDelay = lib.mkOption {
      type = lib.types.numbers.between 0 30;
      default = 3;
      apply = toString;
      description = "Seconds a processing phase (pi compute, answer synthesis) must run before barge-in is armed, so the tail of your last utterance and other transient noise do not interrupt the answer.";
    };

    bargeInMinSpeech = lib.mkOption {
      type = lib.types.numbers.between 0.1 5.0;
      default = 0.5;
      apply = toString;
      description = "Seconds of sustained speech that count as an interruption. Raise it if stray noises keep cutting answers short.";
    };

    bargeInAck = lib.mkOption {
      type = lib.types.str;
      default = "Yes?";
      description = "Phrase spoken when the user interrupts, before listening for the new request.";
    };

    whisperModel = lib.mkOption {
      type = lib.types.path;
      default = "${pkgs.whisper-cpp-model-base-en}/share/whisper-cpp/models/ggml-base.en.bin";
      description = "whisper.cpp ggml model file used for speech-to-text.";
    };

    whisperLanguage = lib.mkOption {
      type = lib.types.str;
      default = "en";
      description = "Language passed to whisper (-l). Use auto for detection.";
    };

    piModel = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "strata-gmktec/qwen3.8-flash-next-gyro-gyro-m";
      description = "Model pattern passed to pi via --model. null keeps pi's own configured default model.";
    };

    extraSystemPrompt = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Override the system prompt appended to pi (TTS formatting + expression control instructions).";
    };

    notifyAppName = lib.mkOption {
      type = lib.types.str;
      default = "Voice Admiral";
      description = "Freedesktop notification app name.";
    };

    debug = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Log every listen, transcript, utterance, and pi call to the service journal.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.user.services.voice-admiral = {
      description = "Voice Admiral voice assistant";
      # Add the current system binaries to the service's PATH
      path = [ "/run/current-system/sw" ];
      # The user session must start user services for this unit to run.
      wantedBy = [ "default.target" ];
      unitConfig.After = [
        "pipewire.service"
        "pulseaudio.service"
      ];
      serviceConfig = {
        ExecStart = "${pkgs.voice-admiral}/bin/voice-admiral";
        Restart = "always";
        RestartSec = 5;
      };
      environment = {
        VOICE_ADMIRAL_WAKE_PHRASE = cfg.wakePhrase;
        VOICE_ADMIRAL_SLEEP_PHRASE = cfg.sleepPhrase;
        VOICE_ADMIRAL_GREETING = cfg.greeting;
        VOICE_ADMIRAL_FAREWELL = cfg.farewell;
        VOICE_ADMIRAL_TTS_BACKEND = cfg.ttsBackend;
        VOICE_ADMIRAL_IDLE_TIMEOUT = cfg.idleTimeout;
        VOICE_ADMIRAL_WAKE_SILENCE_END = cfg.wakeSilenceEnd;
        VOICE_ADMIRAL_SILENCE_END = cfg.silenceEnd;
        VOICE_ADMIRAL_VAD_THRESHOLD = cfg.vadThreshold;
        VOICE_ADMIRAL_MAX_UTTERANCE = cfg.maxUtterance;
        VOICE_ADMIRAL_TTS_MAX_CHARS = cfg.ttsMaxChars;
        VOICE_ADMIRAL_BARGE_IN = lib.boolToString cfg.bargeIn;
        VOICE_ADMIRAL_BARGE_IN_DELAY = cfg.bargeInDelay;
        VOICE_ADMIRAL_BARGE_IN_MIN_SPEECH = cfg.bargeInMinSpeech;
        VOICE_ADMIRAL_BARGE_IN_ACK = cfg.bargeInAck;
        VOICE_ADMIRAL_WHISPER_MODEL = cfg.whisperModel;
        VOICE_ADMIRAL_WHISPER_LANGUAGE = cfg.whisperLanguage;
        VOICE_ADMIRAL_NOTIFY_APP_NAME = cfg.notifyAppName;
      }
      // lib.optionalAttrs (cfg.ttsBackend == "piper") {
        VOICE_ADMIRAL_PIPER_MODEL = cfg.piper.model;
        VOICE_ADMIRAL_PIPER_LENGTH_SCALE = cfg.piper.lengthScale;
      }
      // lib.optionalAttrs (cfg.ttsBackend == "kitten") {
        VOICE_ADMIRAL_VOICE = cfg.kitten.voice;
        VOICE_ADMIRAL_PRESET = cfg.kitten.preset;
        VOICE_ADMIRAL_TTS_ASSETS_DIR = cfg.kitten.model;
        VOICE_ADMIRAL_TTS_DATA_DIR = cfg.kitten.grammarData;
        VOICE_ADMIRAL_TTS_DECODER = cfg.kitten.decoder;
      }
      // lib.optionalAttrs cfg.debug {
        VOICE_ADMIRAL_DEBUG = "1";
      }
      // lib.optionalAttrs (cfg.piModel != null) {
        VOICE_ADMIRAL_PI_MODEL = cfg.piModel;
      }
      // lib.optionalAttrs (cfg.extraSystemPrompt != null) {
        VOICE_ADMIRAL_PI_SYSTEM_PROMPT = cfg.extraSystemPrompt;
      };
    };
  };
}
