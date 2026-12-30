{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.voice-admiral;
in
{
  options.services.voice-admiral = {
    enable = lib.mkEnableOption "Voice Admiral, a whisper.cpp + pi + kitten-tts voice assistant user service";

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

    idleTimeout = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 60;
      apply = toString;
      description = "Seconds of silence after which the assistant goes back to sleep.";
    };

    listenChunk = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 4;
      apply = toString;
      description = "Seconds of microphone audio transcribed per wake-word listen step.";
    };

    silenceEnd = lib.mkOption {
      type = lib.types.number;
      default = 1;
      apply = toString;
      description = "Seconds of trailing silence that mark the end of the user's utterance during a conversation.";
    };

    vadThreshold = lib.mkOption {
      type = lib.types.str;
      default = "2%";
      description = "Lower bound for the sox silence-detection threshold (percent of full scale); it is raised automatically to twice the measured ambient noise peak at the start of each conversation.";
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
      description = "Hard cap in seconds on a single spoken utterance during a conversation.";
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

    ttsModel = lib.mkOption {
      type = lib.types.path;
      default = pkgs.kitten-tts-2-model;
      defaultText = lib.literalExpression "pkgs.kitten-tts-2-model";
      description = "Directory with the KittenTTS2 native assets (passed as --assets).";
    };

    ttsDecoder = lib.mkOption {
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

    ttsGrammarData = lib.mkOption {
      type = lib.types.path;
      default = pkgs.kitten-tts-2-cpp.grammarData;
      defaultText = lib.literalExpression "pkgs.kitten-tts-2-cpp.grammarData";
      description = "Prepared kitten-text-processing grammar data (passed as --data).";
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
        VOICE_ADMIRAL_VOICE = cfg.voice;
        VOICE_ADMIRAL_PRESET = cfg.preset;
        VOICE_ADMIRAL_IDLE_TIMEOUT = cfg.idleTimeout;
        VOICE_ADMIRAL_LISTEN_CHUNK = cfg.listenChunk;
        VOICE_ADMIRAL_SILENCE_END = cfg.silenceEnd;
        VOICE_ADMIRAL_VAD_THRESHOLD = cfg.vadThreshold;
        VOICE_ADMIRAL_MAX_UTTERANCE = cfg.maxUtterance;
        VOICE_ADMIRAL_TTS_MAX_CHARS = cfg.ttsMaxChars;
        VOICE_ADMIRAL_WHISPER_MODEL = cfg.whisperModel;
        VOICE_ADMIRAL_WHISPER_LANGUAGE = cfg.whisperLanguage;
        VOICE_ADMIRAL_TTS_ASSETS_DIR = cfg.ttsModel;
        VOICE_ADMIRAL_TTS_DATA_DIR = cfg.ttsGrammarData;
        VOICE_ADMIRAL_TTS_DECODER = cfg.ttsDecoder;
        VOICE_ADMIRAL_NOTIFY_APP_NAME = cfg.notifyAppName;
      }
      // lib.optionalAttrs cfg.debug {
        VOICE_ADMIRAL_DEBUG = "1";
      }
      // lib.optionalAttrs (cfg.extraSystemPrompt != null) {
        VOICE_ADMIRAL_PI_SYSTEM_PROMPT = cfg.extraSystemPrompt;
      };
    };
  };
}
