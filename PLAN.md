# Voice Admiral Service

The voice admiral service is a script and simple user service that uses `whisper.cpp`,
`pi`, and `kitten-tts-2-cpp` to act as an AI voice assistant. This project is
implemented as a Nix flake that is meant to be used as an input for a NixOS system.

## Components

- whisper.cpp: Speech-to-text
- kitten-tts-2-cpp: Text-to-speech
  - Does not exist in nixpkgs, so may need to be built for nix (source: https://github.com/KittenML/kitten-tts-2-cpp)
- pi: AI inference and tool calls

## Project Layout

```
flake.nix                        # Flake that exposes packages and the NixOS module that users can use
pkgs/by-name                     # Where package definitions go
nixos/modules/voice-admiral.nix  # The NixOS module for the user service
```

## Behavior

The service first waits until a "wake phrase" is spoken and detected by `whisper.cpp`. Once the wake phrase
is detected, it will use `kitten-tts` to say something like, "How can I help?",
then use `whisper.cpp` to listen to the user. That text will be sent to `pi`,
along with an extra system prompt stating that the answer will be piped into
a text-to-speech tool, and should not use markdown formatting, etc., but CAN
use expression control in its answer.

## Example

After the "wake phrase" is detected (e.g. "Hey Mycroft"), whisper will send
spoken text to pi:

```
pi \
  --print \
  --append-system-prompt "Your answer will be piped into a text-to-speech tool. Do not format the text with markdown or other types of formatting. The text-to-speech tool does, however, support expression control. E.g. `[joyful] We actually won the grant <laugh> I can (((hardly))) believe it!`" \
  -- "<text from whisper>"
```

The pi command should append the system prompt with instructions on how to use the
expression control (documented at: https://github.com/KittenML/KittenTTS/blob/main/docs/voices-and-expression.md)

Once the text is piped to `pi`, the output will be piped into the text-to-speech tool:

```
kitten-tts \
  --text "$RESPONSE_FROM_PI" \
  --voice Kiki \
  --preset expressive \
  --output /tmp/response.wav
```

Then the response will be played with `ffplay`:

```
ffplay /tmp/response.wav
```

The response should also be sent using the freedesktop notification interface so
a popup with the text will appear.

Then, after a certain timeout (or if the user says "Go to sleep"), then the script
will revert back to waiting until the wake phrase is said.

## Open Questions

- Can we create a pi session that persists until the timeout happens (or the user says "Go to sleep")?
