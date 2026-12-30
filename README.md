# Voice Admiral

A voice assistant for NixOS: `whisper.cpp` listens for a wake phrase, [`pi`](https://github.com/earendil-works/pi) answers, and a text-to-speech backend speaks the reply (with a freedesktop notification popup). The backend is selectable: [`piper-tts`](https://github.com/OHF-Voice/piper1-gpl) by default, or [`kitten-tts-2-cpp`](https://github.com/KittenML/kitten-tts-2-cpp) for expressive speech. See [PLAN.md](PLAN.md) for the design.

## Components

| Component | Role | Source |
|---|---|---|
| `whisper-cpp-vulkan` | speech-to-text (wake phrase + dictation, Vulkan backend) | nixpkgs |
| `pi` (`pi-coding-agent`) | AI inference and tool calls | nixpkgs |
| `svar` | voice-activated recording, both wake-word listening and user utterances | this flake (not in nixpkgs) |
| `piper-tts` | default text-to-speech | nixpkgs |
| `piper-voice-en-us-ryan-high` | default Piper voice (CC BY-NC-SA 4.0) | this flake (Hugging Face) |
| `kitten-tts-2-cpp` | optional expressive text-to-speech | this flake (not in nixpkgs) |
| `kitten-tts-2-model` | KittenTTS2 GGUF + decoder + voices | this flake (Hugging Face) |
| `whisper-cpp-model-base-en` | default whisper ggml model | this flake (Hugging Face) |

## Usage as a NixOS input

```nix
# flake.nix of your system
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    voice-admiral.url = "github:ShadowApex/voice-admiral-nix";
  };

  outputs = { self, nixpkgs, voice-admiral, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        voice-admiral.nixosModules.default
        ({ pkgs, ... }: {
          # The model assets use the Stellon Labs community license.
          nixpkgs.config.allowUnfree = true;
          # Provides pkgs.voice-admiral and the model packages used below.
          nixpkgs.overlays = [ voice-admiral.overlays.default ];

          services.voice-admiral = {
            enable = true;
            wakePhrase = "hey admiral";
            idleTimeout = 60;

            # Default: piper with en_US-ryan-high. Use kitten for expression tags.
            ttsBackend = "piper";
            # piModel = "strata-gmktec/qwen3.8-flash-next-gyro-gyro-m"; # pi --model (default: pi's own config)
            # piper.model = "${pkgs.piper-voice-en-us-ryan-high}/share/piper-voices/en_US-ryan-high.onnx";
            # piper.lengthScale = 1.1; # slower speech
            # kitten.voice = "Kiki";   # kitten backend only
            # kitten.preset = "expressive";
          };
        })
      ];
    };
  };
}
```

The service starts as a systemd **user** unit (`voice-admiral.service`); it needs a running user session with audio (PipeWire/PulseAudio) and a D-Bus session for `notify-send`. `pi` ships with the service (nixpkgs `pi-coding-agent`); its auth/config lives in the user's home as usual.

## Choosing a TTS backend

| | `piper` (default) | `kitten` |
|---|---|---|
| Package | nixpkgs `piper-tts` | this flake `kitten-tts-2-cpp` |
| Speed | fast (sub-second for a sentence) | slow: ~5 s of compute per second of speech |
| Options | `piper.model`, `piper.lengthScale` | `kitten.model`, `kitten.voice`, `kitten.preset`, `kitten.decoder`, `kitten.grammarData` |
| Expression | plain text only | `[joyful]`, `<laugh>`, `(((emphasis)))` |
| Default model | `piper-voice-en-us-ryan-high` (CC BY-NC-SA 4.0) | `kitten-tts-2-model` (Stellon Labs community license) |

Backend-specific settings live under `services.voice-admiral.piper.*` and `services.voice-admiral.kitten.*`; only the set matching `ttsBackend` is passed to the service. The old top-level KittenTTS options (`voice`, `preset`, `ttsModel`, `ttsDecoder`, `ttsGrammarData`) still resolve through `mkRenamedOptionModule`, with a warning.

Both model licenses are non-commercial/non-free, so `nixpkgs.config.allowUnfree = true;` is required either way. The system prompt handed to `pi` only mentions KittenTTS expression tags when `ttsBackend = "kitten"`, so Piper never reads tags aloud.

## Running manually

```sh
export VOICE_ADMIRAL_WHISPER_MODEL=$(nix build --no-link --print-out-paths .#whisper-cpp-model-base-en)/share/whisper-cpp/models/ggml-base.en.bin

# Piper (default backend)
export VOICE_ADMIRAL_PIPER_MODEL=$(nix build --no-link --print-out-paths .#piper-voice-en-us-ryan-high)/share/piper-voices/en_US-ryan-high.onnx

# Or KittenTTS
export VOICE_ADMIRAL_TTS_BACKEND=kitten
export VOICE_ADMIRAL_TTS_ASSETS_DIR=$(nix build --no-link --print-out-paths .#kitten-tts-2-model)
export VOICE_ADMIRAL_TTS_DATA_DIR=$(nix build --no-link --print-out-paths .#kitten-tts-2-cpp.grammarData)

nix run .#voice-admiral
```

Set `VOICE_ADMIRAL_DEBUG=1` (or `services.voice-admiral.debug = true;`) to log every listen, transcript, utterance, and pi call to stderr / the service journal.

The model assets (~1.6 GB for KittenTTS, ~115 MB for the Piper voice) are fetched into the Nix store on first build; after that synthesis runs fully offline.

## Conversation flow

1. Wait: `svar` records each burst of speech (up to `maxUtterance` seconds), transcribes it, and wakes the assistant when the transcript contains the wake phrase.
2. Speak the greeting; open a fresh `pi --session-id` conversation.
3. Each turn: wait for you to start talking (svar voice-activated recording), record until `silenceEnd` seconds of trailing silence say the question is finished, then transcribe → ask `pi` (with a TTS-shaped system prompt, plus KittenTTS expression controls like `[joyful]`, `<laugh>`, `(((emphasis)))` when the kitten backend is selected) → speak with the configured backend, play via `ffplay`, and `notify-send` the text.
   While `pi` computes and the answer synthesizes, the microphone stays open: after `bargeInDelay` seconds of the phase, speaking `bargeInMinSpeech` seconds cuts the answer short, the assistant says `bargeInAck`, and listens for the new request. Playback of the spoken answer itself is not interruptible (that would let the assistant's own voice interrupt it).
4. On "go to sleep" or `idleTimeout` seconds of silence, speak the farewell and return to step 1 (the pi session is not reused).

## Tuning speech detection

| Option | Env var | Default | Meaning |
|---|---|---|---|
| `wakeSilenceEnd` | `VOICE_ADMIRAL_WAKE_SILENCE_END` | `1` | Seconds of trailing silence that end a wake-phrase recording. Keep it short so the greeting is responsive. |
| `silenceEnd` | `VOICE_ADMIRAL_SILENCE_END` | `2` | Seconds of trailing silence that end an utterance. Raise it if the assistant interrupts you mid-thought. |
| `vadThreshold` | `VOICE_ADMIRAL_VAD_THRESHOLD` | `-40` | svar activation threshold, in dB RMS relative to full scale (negative). Lower it (more negative) if room noise keeps the assistant listening, raise it (towards 0) if quiet speech never triggers. `svar --sig-meter` shows the live signal level. |
| `maxUtterance` | `VOICE_ADMIRAL_MAX_UTTERANCE` | `30` | Hard cap on one utterance, so a noisy room cannot keep the microphone open forever. |
| `bargeIn` (enable) | `VOICE_ADMIRAL_BARGE_IN` | enabled | Let the user interrupt `pi` and answer synthesis by speaking. |
| `bargeInDelay` | `VOICE_ADMIRAL_BARGE_IN_DELAY` | `3` | Seconds a processing phase must run before barge-in is armed. Raise it if the answer keeps getting cut by noise right after you speak. |
| `bargeInMinSpeech` | `VOICE_ADMIRAL_BARGE_IN_MIN_SPEECH` | `0.5` | Seconds of sustained speech that count as an interruption. Raise it if stray noises keep cutting answers short. |
| `bargeInAck` | `VOICE_ADMIRAL_BARGE_IN_ACK` | `Yes?` | Phrase spoken when an interrupt lands, before listening for the new request. |

svar records only while the live 100 ms signal RMS exceeds the threshold, and keeps a `silenceEnd`-second fadeout after the level drops, so short pauses inside an utterance are tolerated and the recording stops by itself.

The wake-word phase uses the same `svar` recording path as conversations, so whisper only transcribes speech instead of fixed `listenChunk`-sized chunks of silence. The old `listenChunk` option was removed; tune `wakeSilenceEnd` and `vadThreshold` instead.
