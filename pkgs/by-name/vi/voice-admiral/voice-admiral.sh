#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Voice Admiral — wake-word voice assistant.
#
# Loop: listen for a wake phrase (whisper.cpp) -> greet (piper-tts or
# kitten-tts) -> transcribe the user's request -> ask pi (persistent session
# per wake cycle) -> speak the answer and show a desktop notification.
# Returns to wake-word listening after "Go to sleep" or an idle timeout.
#
# All knobs are environment variables, normally set by the NixOS module.

set -euo pipefail

# ---------------------------------------------------------------- config ---
WAKE_PHRASE="${VOICE_ADMIRAL_WAKE_PHRASE:-hey admiral}"
SLEEP_PHRASE="${VOICE_ADMIRAL_SLEEP_PHRASE:-go to sleep}"
GREETING="${VOICE_ADMIRAL_GREETING:-How can I help?}"
FAREWELL="${VOICE_ADMIRAL_FAREWELL:-Going to sleep.}"
TTS_BACKEND="${VOICE_ADMIRAL_TTS_BACKEND:-piper}" # piper | kitten
VOICE="${VOICE_ADMIRAL_VOICE:-Kiki}"
PRESET="${VOICE_ADMIRAL_PRESET:-expressive}"
IDLE_TIMEOUT="${VOICE_ADMIRAL_IDLE_TIMEOUT:-60}"   # seconds
LISTEN_CHUNK="${VOICE_ADMIRAL_LISTEN_CHUNK:-4}"    # seconds per wake-word listen chunk
SILENCE_END="${VOICE_ADMIRAL_SILENCE_END:-2}"      # trailing silence (s) that ends an utterance
VAD_THRESHOLD="${VOICE_ADMIRAL_VAD_THRESHOLD:--40}" # svar activation threshold (dB RMS below full scale)
MAX_UTTERANCE="${VOICE_ADMIRAL_MAX_UTTERANCE:-30}" # hard cap on one utterance (seconds)
TTS_MAX_CHARS="${VOICE_ADMIRAL_TTS_MAX_CHARS-400}" # cap on characters spoken per answer (0 disables)
WHISPER_LANGUAGE="${VOICE_ADMIRAL_WHISPER_LANGUAGE:-en}"
DEBUG="${VOICE_ADMIRAL_DEBUG:-}"

WHISPER_MODEL="${VOICE_ADMIRAL_WHISPER_MODEL:-}" # ggml model .bin
PIPER_MODEL="${VOICE_ADMIRAL_PIPER_MODEL:-}"     # piper voice .onnx
PIPER_LENGTH_SCALE="${VOICE_ADMIRAL_PIPER_LENGTH_SCALE:-1.0}"
TTS_ASSETS="${VOICE_ADMIRAL_TTS_ASSETS_DIR:-}"   # --assets dir
TTS_DATA="${VOICE_ADMIRAL_TTS_DATA_DIR:-}"       # grammar data dir
TTS_DECODER="${VOICE_ADMIRAL_TTS_DECODER:-}"     # --decoder (default|student_w4)
RESPONSE_WAV="${VOICE_ADMIRAL_RESPONSE_WAV:-/tmp/response.wav}"
STATE_DIR="${VOICE_ADMIRAL_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/voice-admiral}"
NOTIFY_APP_NAME="${VOICE_ADMIRAL_NOTIFY_APP_NAME:-Voice Admiral}"

SYSTEM_PROMPT_HEAD='Your answer will be piped into a text-to-speech tool. Do not format the text with markdown or other types of formatting.'
SYSTEM_PROMPT_TAIL='Keep answers short and conversational; they are spoken, not read. Keep them terse.'
KITTEN_EXPRESSION_PROMPT=' The text-to-speech tool does, however, support expression control. Use it sparingly and only when it fits the conversation:
- Emotion: a leading tag sets the emotion for the whole line, e.g. "[joyful] We actually won the grant!". Recognised tags: [angry] [contemplative] [excited] [joyful] [mundane] [nervous] [sad] [stern] [surprised] [tender].
- Vocal events: inline tags insert a non-verbal beat anywhere, e.g. "We won <laugh> I can hardly believe it.". Recognised tags: <gasp> <giggle> <growl> <gulp> <laugh> <pause> <scoff> <sigh> <sob> <um>.
- Emphasis: triple parentheses stress a word or short phrase, e.g. "I told you (((never))) to open that door.".
Example: "[joyful] We actually won the grant <laugh> I can (((hardly))) believe it!"'

# Piper reads plain text, so only KittenTTS is told about expression tags.
if [ "$TTS_BACKEND" = kitten ]; then
  DEFAULT_SYSTEM_PROMPT="$SYSTEM_PROMPT_HEAD$KITTEN_EXPRESSION_PROMPT $SYSTEM_PROMPT_TAIL"
else
  DEFAULT_SYSTEM_PROMPT="$SYSTEM_PROMPT_HEAD $SYSTEM_PROMPT_TAIL"
fi

PI_SYSTEM_PROMPT="${VOICE_ADMIRAL_PI_SYSTEM_PROMPT:-$DEFAULT_SYSTEM_PROMPT}"
PI_MODEL="${VOICE_ADMIRAL_PI_MODEL:-}"      # pi --model pattern; empty keeps pi's own default

# ---------------------------------------------------------------- setup ---
debug() {
  [ -n "$DEBUG" ] || return 0
  printf 'voice-admiral[debug]: %s\n' "$*" >&2
}

lower() { tr '[:upper:]' '[:lower:]'; }

require() {
  command -v "$1" >/dev/null 2>&1 || {
    printf 'voice-admiral: required command not found: %s\n' "$1" >&2
    exit 1
  }
}

case "$TTS_BACKEND" in
  piper) require piper ;;
  kitten) require kitten-tts ;;
  *)
    printf 'voice-admiral: VOICE_ADMIRAL_TTS_BACKEND must be piper or kitten (got: %s)\n' "$TTS_BACKEND" >&2
    exit 1
    ;;
esac

require whisper-cli
require ffplay
require arecord
require svar
require awk
require pi

if [ -z "$WHISPER_MODEL" ] || [ ! -f "$WHISPER_MODEL" ]; then
  printf 'voice-admiral: VOICE_ADMIRAL_WHISPER_MODEL must point to a whisper ggml model file (got: %s)\n' "$WHISPER_MODEL" >&2
  exit 1
fi

if [ "$TTS_BACKEND" = piper ] && { [ -z "$PIPER_MODEL" ] || [ ! -f "$PIPER_MODEL" ]; }; then
  printf 'voice-admiral: VOICE_ADMIRAL_PIPER_MODEL must point to a Piper .onnx voice model (got: %s)\n' "$PIPER_MODEL" >&2
  exit 1
fi

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/voice-admiral.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

mkdir -p "$STATE_DIR"

WAKE_PHRASE_LC="$(printf '%s' "$WAKE_PHRASE" | lower)"
SLEEP_PHRASE_LC="$(printf '%s' "$SLEEP_PHRASE" | lower)"

# ---------------------------------------------------------------- output ---
clamp_text() {
  # Truncate text that is too long before synthesis: synthesis is slow on
  # this machine (kitten-tts needs roughly 5 s of compute per second of
  # speech), so long answers feel like the assistant froze. Prefer ending on
  # a whole sentence.
  local text
  text="$(printf '%s' "$1" | tr '\n' ' ')"
  if [ "$TTS_MAX_CHARS" -le 0 ] || [ "${#text}" -le "$TTS_MAX_CHARS" ]; then
    printf '%s' "$text"
    return 0
  fi
  local cut="${text:0:TTS_MAX_CHARS}" kept
  kept="$(printf '%s' "$cut" | awk -v min="$((TTS_MAX_CHARS / 2))" '{
    for (i = length($0); i >= min; i--) {
      c = substr($0, i, 1)
      if (c == "." || c == "!" || c == "?") { print substr($0, 1, i); exit }
    }
    sub(/ [^ ]*$/, "", $0)
    print $0
  }')"
  printf '%s' "${kept:-$cut}"
}

synth_piper() {
  # Piper takes the text on stdin and writes the wav given with -f; the voice
  # config is the .onnx.json file sitting next to the model.
  local text="$1" out="$2"
  printf '%s\n' "$text" | piper -m "$PIPER_MODEL" -f "$out" --length-scale "$PIPER_LENGTH_SCALE"
}

synth_kitten() {
  local text="$1" out="$2"
  local args=(--text "$text" --voice "$VOICE" --preset "$PRESET" --output "$out")
  [ -n "$TTS_ASSETS" ] && args+=(--assets "$TTS_ASSETS")
  [ -n "$TTS_DATA" ] && args+=(--data "$TTS_DATA")
  [ -n "$TTS_DECODER" ] && args+=(--decoder "$TTS_DECODER")
  kitten-tts "${args[@]}"
}

speak() {
  # Synthesize with the configured backend, then play the wav with ffplay.
  # When a notification text is given it is shown after synthesis, just as
  # speech begins. The notification keeps the full text even when the spoken
  # form is clamped.
  local text="$1"
  local notification="${2:-}"
  local out="$RESPONSE_WAV"
  local log="$work_dir/$TTS_BACKEND.log"
  [ -n "$out" ] || out="$work_dir/response.wav"
  text="$(clamp_text "$text")"
  debug "speak: $text"
  if "synth_$TTS_BACKEND" "$text" "$out" >"$log" 2>&1; then
    if [ -n "$notification" ]; then
      notify "$notification"
    fi
    debug "speak: playing $out"
    ffplay -nodisp -autoexit -loglevel quiet "$out" 2>/dev/null || true
  else
    printf 'voice-admiral: %s failed for text: %s\n' "$TTS_BACKEND" "$text" >&2
    tail -n 5 "$log" >&2
  fi
}

notify() {
  debug "notify: $1"
  command -v notify-send >/dev/null 2>&1 || return 0
  notify-send --app-name="$NOTIFY_APP_NAME" "Voice Admiral" "$1" 2>/dev/null || true
}

# ------------------------------------------------------------------ input --
listen() {
  # Record one chunk of audio and return its transcription on stdout.
  local seconds="$1"
  local wav="$work_dir/chunk.wav"
  local transcript
  debug "listen: recording ${seconds}s"
  rm -f "$wav"
  if ! arecord -q -r 16000 -c 1 -f S16_LE -d "$seconds" "$wav" 2>"$work_dir/arecord.err"; then
    debug "listen: arecord failed: $(<"$work_dir/arecord.err")"
    sleep 1
    return 0
  fi
  [ -s "$wav" ] || {
    debug "listen: no audio captured"
    return 0
  }
  transcript="$(transcribe "$wav")"
  debug "listen: transcript: ${transcript:-<empty>}"
  printf '%s\n' "$transcript"
}

transcribe() {
  # Transcribe a wav file and return the text on stdout. Whisper emits
  # bracket-only hallucinations ((baby cooing), [Silence], ...) for noise,
  # so drop those lines.
  whisper-cli -m "$WHISPER_MODEL" -l "$WHISPER_LANGUAGE" -np -nt -t "${VOICE_ADMIRAL_WHISPER_THREADS:-$(nproc)}" "$wav" 2>/dev/null |
    grep -vE '^[[:space:]]*[(<[].*[])>][[:space:]]*$' |
    grep -v '^[[:space:]]*$' || true
}

listen_utterance() {
  # Wait for the user to start talking, then record until SILENCE_END seconds
  # of trailing silence (or max_seconds of total wait + speech, whichever
  # comes first) and return the transcription of the utterance on stdout.
  # Prints nothing when no utterance was detected.
  #
  # svar records only while the microphone level exceeds VAD_THRESHOLD and
  # keeps writing for its -o fadeout (SILENCE_END) afterwards. It runs until
  # stopped and creates its output file on the first trigger, so poll that
  # file: once it exists and stops growing (the fadeout has elapsed), stop
  # svar with SIGTERM, which flushes the wav and writes its header.
  local max_seconds="$1"
  local wav="$work_dir/utterance.wav"
  local transcript
  debug "listen: waiting for utterance (max ${max_seconds}s, silence-end ${SILENCE_END}s)"
  rm -f "$wav"
  svar -t wav -r 16000 -c 1 -f s16le -l "$VAD_THRESHOLD" \
    -o "$SILENCE_END" "$work_dir/utterance" \
    >"$work_dir/svar.log" 2>&1 &
  local svar_pid=$! status=0
  local deadline=$(( $(date +%s) + max_seconds ))
  local now size=0 last_size=-1 quiet=0

  while :; do
    sleep 1
    now="$(date +%s)"
    size="$(wc -c <"$wav" 2>/dev/null || echo 0)"
    if [ "$size" -ne "$last_size" ]; then
      last_size="$size"
      quiet=0
    elif [ "$size" -gt 0 ]; then
      # No new audio for a second: the fadeout has run out, so the utterance
      # is complete (during speech the file grows several times per second).
      quiet=$((quiet + 1))
    fi
    [ "$quiet" -ge 1 ] && break
    [ "$now" -ge "$deadline" ] && break
    kill -0 "$svar_pid" 2>/dev/null || break
  done

  kill "$svar_pid" 2>/dev/null || true
  wait "$svar_pid" 2>/dev/null || status=$?
  if [ "$size" -eq 0 ] && [ "$status" -ne 143 ]; then
    debug "listen: svar failed: $(<"$work_dir/svar.log")"
    sleep 1
    return 0
  fi

  # 16 kHz 16-bit mono is 32000 bytes/s; a stub of well under a second means
  # no real utterance was captured.
  if [ "$(wc -c <"$wav" 2>/dev/null || echo 0)" -lt 4000 ]; then
    debug "listen: no utterance detected"
    return 0
  fi
  transcript="$(transcribe "$wav")"
  debug "listen: transcript: ${transcript:-<empty>}"
  printf '%s\n' "$transcript"
}

# ---------------------------------------------------------------- session --
conversation() {
  speak "$GREETING"
  # One pi session id per wake cycle: context persists across turns and is
  # dropped when the service goes back to sleep.
  local session_id
  session_id="$(cat /proc/sys/kernel/random/uuid)"
  debug "conversation: session $session_id"
  local last_activity now remaining text answer
  last_activity="$(date +%s)"

  while :; do
    now="$(date +%s)"
    remaining=$((IDLE_TIMEOUT - (now - last_activity)))
    if [ "$remaining" -le 0 ]; then
      debug "conversation: idle timeout after ${IDLE_TIMEOUT}s"
      speak "$FAREWELL"
      return 0
    fi
    [ "$remaining" -gt "$MAX_UTTERANCE" ] && remaining="$MAX_UTTERANCE"

    text="$(listen_utterance "$remaining")"
    if [ -z "${text//[[:space:]]/}" ]; then
      continue
    fi
    last_activity="$(date +%s)"

    if [[ "$(printf '%s' "$text" | lower)" == *"$SLEEP_PHRASE_LC"* ]]; then
      debug "conversation: sleep phrase detected"
      speak "$FAREWELL"
      return 0
    fi

    notify "You: $text"
    local pi_args=(--print --session-id "$session_id" --append-system-prompt "$PI_SYSTEM_PROMPT")
    [ -n "$PI_MODEL" ] && pi_args+=(--model "$PI_MODEL")
    debug "pi: asking: $text (model: ${PI_MODEL:-default})"
    answer="$(pi "${pi_args[@]}" -- "$text" 2>>"$STATE_DIR/pi.log" || true)"
    debug "pi: answer: ${answer:-<empty>}"
    if [ -n "${answer//[[:space:]]/}" ]; then
      speak "$answer" "Admiral: $answer"
    fi
  done
}

# ------------------------------------------------------------------- main --
printf 'voice-admiral: listening for wake phrase %q (model: %s)\n' "$WAKE_PHRASE" "$WHISPER_MODEL" >&2

while :; do
  text="$(listen "$LISTEN_CHUNK")"
  if [ -n "${text//[[:space:]]/}" ] &&
    [[ "$(printf '%s' "$text" | lower)" == *"$WAKE_PHRASE_LC"* ]]; then
    debug "wake phrase detected"
    conversation
  fi
done
