#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Voice Admiral — wake-word voice assistant.
#
# Loop: wait for speech (svar), transcribe it (whisper.cpp), and wake on the
# wake phrase -> greet (piper/kitten TTS) -> transcribe the user's request ->
# ask pi (persistent session per wake cycle) -> speak the answer and show a
# desktop notification.
# Returns to wake-word listening after "Go to sleep" or an idle timeout.
#
# While pi computes and the answer synthesizes (the silent phases), the
# microphone stays open: speaking interrupts the answer (barge-in).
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
WAKE_SILENCE_END="${VOICE_ADMIRAL_WAKE_SILENCE_END:-1}" # trailing silence (s) ending a wake-phrase clip
SILENCE_END="${VOICE_ADMIRAL_SILENCE_END:-2}"      # trailing silence (s) that ends an utterance
VAD_THRESHOLD="${VOICE_ADMIRAL_VAD_THRESHOLD:--40}" # svar activation threshold (dB RMS below full scale)
MAX_UTTERANCE="${VOICE_ADMIRAL_MAX_UTTERANCE:-30}" # hard cap on one recording (seconds)
BARGE_IN="${VOICE_ADMIRAL_BARGE_IN:-1}"           # 1 lets the user interrupt processing by speaking
BARGE_IN_DELAY="${VOICE_ADMIRAL_BARGE_IN_DELAY:-3}" # seconds of a phase before barge-in is armed
BARGE_MIN_SPEECH="${VOICE_ADMIRAL_BARGE_IN_MIN_SPEECH:-0.5}" # sustained speech (s) that counts as an interrupt
BARGE_ACK="${VOICE_ADMIRAL_BARGE_IN_ACK:-Yes?}"   # spoken when an interrupt lands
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
BARGE_IN_ENABLED=0
{ [ "$BARGE_IN" = 1 ] || [ "$BARGE_IN" = true ]; } && BARGE_IN_ENABLED=1
# 16 kHz 16-bit mono is 32000 bytes/s.
BARGE_MIN_BYTES="$(awk -v s="$BARGE_MIN_SPEECH" 'BEGIN{printf "%d\n", 32000 * s}')"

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
  # form is clamped. A third argument of 1 watches for barge-in during
  # synthesis (the slow, silent phase): the user talking cuts the answer short
  # and speak returns 1 so the caller can handle the interruption.
  local text="$1"
  local notification="${2:-}"
  local barge="${3:-}"
  local out="$RESPONSE_WAV"
  local log="$work_dir/$TTS_BACKEND.log"
  [ -n "$out" ] || out="$work_dir/response.wav"
  text="$(clamp_text "$text")"
  debug "speak: $text"
  "synth_$TTS_BACKEND" "$text" "$out" >"$log" 2>&1 &
  local synth_pid=$! rc=0
  if [ "$barge" = 1 ]; then
    wait_with_barge_in "$synth_pid" || rc=$?
    if [ "$rc" = 200 ]; then
      debug "speak: user interrupted synthesis"
      return 1
    fi
  else
    wait "$synth_pid" || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    printf 'voice-admiral: %s failed for text: %s\n' "$TTS_BACKEND" "$text" >&2
    tail -n 5 "$log" >&2
    return 0
  fi
  if [ -n "$notification" ]; then
    notify "$notification"
  fi
  debug "speak: playing $out"
  ffplay -nodisp -autoexit -loglevel quiet "$out" 2>/dev/null || true
}

notify() {
  debug "notify: $1"
  command -v notify-send >/dev/null 2>&1 || return 0
  notify-send --app-name="$NOTIFY_APP_NAME" "Voice Admiral" "$1" 2>/dev/null || true
}

# ------------------------------------------------------------------ input --
transcribe() {
  # Transcribe a wav file and return the text on stdout. Whisper emits
  # bracket-only hallucinations ((baby cooing), [Silence], ...) for noise,
  # so drop those lines.
  whisper-cli -m "$WHISPER_MODEL" -l "$WHISPER_LANGUAGE" -np -nt -t "${VOICE_ADMIRAL_WHISPER_THREADS:-$(nproc)}" "$wav" 2>/dev/null |
    grep -vE '^[[:space:]]*[(<[].*[])>][[:space:]]*$' |
    grep -v '^[[:space:]]*$' || true
}

listen_utterance() {
  # Wait for the user to start talking, then record until silence_end seconds
  # of trailing silence (or max_seconds of total wait + speech, whichever
  # comes first) and return the transcription of the utterance on stdout.
  # silence_end defaults to SILENCE_END. Prints nothing when no utterance was
  # detected.
  #
  # svar records only while the microphone level exceeds VAD_THRESHOLD and
  # keeps writing for its -o fadeout (silence_end) afterwards. It runs until
  # stopped and creates its output file on the first trigger, so poll that
  # file: once it exists and stops growing (the fadeout has elapsed), stop
  # svar with SIGTERM, which flushes the wav and writes its header.
  local max_seconds="$1"
  local silence_end="${2:-$SILENCE_END}"
  local wav="$work_dir/utterance.wav"
  local transcript
  debug "listen: waiting for utterance (max ${max_seconds}s, silence-end ${silence_end}s)"
  rm -f "$wav"
  svar -t wav -r 16000 -c 1 -f s16le -l "$VAD_THRESHOLD" \
    -o "$silence_end" "$work_dir/utterance" \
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

# ---------------------------------------------------------------- barge-in -
wait_with_barge_in() {
  # Wait for the given pid. While it runs, a background svar watches the
  # microphone; sustained speech (BARGE_MIN_SPEECH seconds) kills the process
  # and returns 200. Returns the process' exit status otherwise. Barge-in is
  # only ever watched during the silent phases (pi compute, TTS synthesis),
  # so the assistant's own speech can never re-trigger the microphone. The
  # watcher only starts BARGE_IN_DELAY seconds into the phase, so the tail of
  # the last utterance and other transient noise cannot interrupt.
  local pid="$1" rc=0 interrupted=0 svar_pid=""
  local base="$work_dir/barge"
  if [ "$BARGE_IN_ENABLED" != 1 ]; then
    wait "$pid" 2>/dev/null || rc=$?
    return "$rc"
  fi
  local grace_end
  grace_end="$(awk -v t="$(date +%s.%N)" -v d="$BARGE_IN_DELAY" 'BEGIN{printf "%.3f\n", t + d}')"
  while kill -0 "$pid" 2>/dev/null; do
    if [ -z "$svar_pid" ]; then
      if awk -v n="$(date +%s.%N)" -v g="$grace_end" 'BEGIN{exit !(n >= g)}'; then
        rm -f "$base.wav"
        svar -t wav -r 16000 -c 1 -f s16le -l "$VAD_THRESHOLD" -o 0.2 "$base" \
          >"$work_dir/barge.log" 2>&1 &
        svar_pid=$!
      fi
    elif [ "$(wc -c <"$base.wav" 2>/dev/null || echo 0)" -ge "$BARGE_MIN_BYTES" ]; then
      interrupted=1
      break
    fi
    sleep 0.25
  done
  if [ -n "$svar_pid" ]; then
    kill "$svar_pid" 2>/dev/null || true
    wait "$svar_pid" 2>/dev/null || true
  fi
  if [ "$interrupted" = 1 ]; then
    debug "barge-in: interrupting pid $pid"
    kill "$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null || rc=$?
  [ "$interrupted" = 1 ] && return 200
  return "$rc"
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
    pi "${pi_args[@]}" -- "$text" >"$work_dir/answer" 2>>"$STATE_DIR/pi.log" &
    local pi_pid=$! rc=0
    wait_with_barge_in "$pi_pid" || rc=$?
    if [ "$rc" = 200 ]; then
      debug "conversation: user interrupted pi"
      last_activity="$(date +%s)"
      speak "$BARGE_ACK"
      continue
    fi
    answer="$(cat "$work_dir/answer" 2>/dev/null || true)"
    debug "pi: answer: ${answer:-<empty>}"
    if [ -n "${answer//[[:space:]]/}" ]; then
      speak "$answer" "Admiral: $answer" 1 || {
        last_activity="$(date +%s)"
        speak "$BARGE_ACK"
      }
    fi
  done
}

# ------------------------------------------------------------------- main --
printf 'voice-admiral: listening for wake phrase %q (model: %s)\n' "$WAKE_PHRASE" "$WHISPER_MODEL" >&2

while :; do
  text="$(listen_utterance "$MAX_UTTERANCE" "$WAKE_SILENCE_END")"
  if [ -n "${text//[[:space:]]/}" ] &&
    [[ "$(printf '%s' "$text" | lower)" == *"$WAKE_PHRASE_LC"* ]]; then
    debug "wake phrase detected"
    conversation
  fi
done
