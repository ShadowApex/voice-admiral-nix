# Voice Admiral

A voice assistant for NixOS: `whisper.cpp` listens for a wake phrase, [`pi`](https://github.com/earendil-works/pi) answers, and [`kitten-tts-2-cpp`](https://github.com/KittenML/kitten-tts-2-cpp) speaks the reply (with a freedesktop notification popup). See [PLAN.md](PLAN.md) for the design.

## Components

| Component | Role | Source |
|---|---|---|
| `whisper-cpp-vulkan` | speech-to-text (wake phrase + dictation, Vulkan backend) | nixpkgs |
| `pi` (`pi-coding-agent`) | AI inference and tool calls | nixpkgs |
| `kitten-tts-2-cpp` | text-to-speech | this flake (not in nixpkgs) |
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
        ({ ... }: {
          # The model assets use the Stellon Labs community license.
          nixpkgs.config.allowUnfree = true;

          services.voice-admiral = {
            enable = true;
            wakePhrase = "hey admiral";
            voice = "Kiki";
            preset = "expressive";
            idleTimeout = 60;
          };
        })
      ];
    };
  };
}
```

The service starts as a systemd **user** unit (`voice-admiral.service`); it needs a running user session with audio (PipeWire/PulseAudio) and a D-Bus session for `notify-send`. `pi` ships with the service (nixpkgs `pi-coding-agent`); its auth/config lives in the user's home as usual.

## Running manually

```sh
export VOICE_ADMIRAL_WHISPER_MODEL=$(nix build --no-link --print-out-paths .#whisper-cpp-model-base-en)/share/whisper-cpp/models/ggml-base.en.bin
export VOICE_ADMIRAL_TTS_ASSETS_DIR=$(nix build --no-link --print-out-paths .#kitten-tts-2-model)
export VOICE_ADMIRAL_TTS_DATA_DIR=$(nix build --no-link --print-out-paths .#kitten-tts-2-cpp.grammarData)
nix run .#voice-admiral
```

Set `VOICE_ADMIRAL_DEBUG=1` (or `services.voice-admiral.debug = true;`) to log every listen, transcript, utterance, and pi call to stderr / the service journal.

The model assets (~1.6 GB) are fetched into the Nix store on first build; after that `kitten-tts` runs fully offline via `--assets`.

## Conversation flow

1. Wait: transcribe short mic chunks until the wake phrase appears.
2. Speak the greeting; open a fresh `pi --session-id` conversation.
3. Each turn: wait for you to start talking (sox silence detection), record until `silenceEnd` seconds of trailing silence say the question is finished, then transcribe → ask `pi` (with a TTS-shaped system prompt, including KittenTTS expression controls like `[joyful]`, `<laugh>`, `(((emphasis)))`) → speak with `--preset expressive`, play via `ffplay`, and `notify-send` the text.
4. On "go to sleep" or `idleTimeout` seconds of silence, speak the farewell and return to step 1 (the pi session is not reused).

## Tuning end-of-speech detection

| Option | Env var | Default | Meaning |
|---|---|---|---|
| `silenceEnd` | `VOICE_ADMIRAL_SILENCE_END` | `1` | Seconds of trailing silence that end an utterance. Raise it if the assistant interrupts you mid-thought. |
| `vadThreshold` | `VOICE_ADMIRAL_VAD_THRESHOLD` | `2%` | sox silence threshold (percent of full scale). Raise it if room noise keeps the assistant listening, lower it if quiet speech never triggers. |
| `maxUtterance` | `VOICE_ADMIRAL_MAX_UTTERANCE` | `30` | Hard cap on one utterance, so a noisy room cannot keep the microphone open forever. |

The wake-word phase is unchanged: it still transcribes `listenChunk`-sized chunks. `arecord` handles that; `sox` (also in the package's runtime PATH) handles the VAD recording.
