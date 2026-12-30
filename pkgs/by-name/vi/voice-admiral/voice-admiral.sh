#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Voice Admiral — wake-word voice assistant.
#
# Loop: listen for a wake phrase (whisper.cpp) -> greet (kitten-tts) ->
# transcribe the user's request -> ask pi (persistent session per wake
# cycle) -> speak the answer (kitten-tts) and show a desktop notification.
# Returns to wake-word listening after "Go to sleep" or an idle timeout.
#
# All knobs are environment variables, normally set by the NixOS module.

set -euo pipefail

# ---------------------------------------------------------------- config ---
WAKE_PHRASE="${VOICE_ADMIRAL_WAKE_PHRASE:-hey admiral}"
SLEEP_PHRASE="${VOICE_ADMIRAL_SLEEP_PHRASE:-go to sleep}"
GREETING="${VOICE_ADMIRAL_GREETING:-How can I help?}"
FAREWELL="${VOICE_ADMIRAL_FAREWELL:-Going to sleep.}"
VOICE="${VOICE_ADMIRAL_VOICE:-Kiki}"
PRESET="${VOICE_ADMIRAL_PRESET:-expressive}"
IDLE_TIMEOUT="${VOICE_ADMIRAL_IDLE_TIMEOUT:-60}"          # seconds
LISTEN_CHUNK="${VOICE_ADMIRAL_LISTEN_CHUNK:-4}"           # seconds per wake-word listen chunk
SILENCE_END="${VOICE_ADMIRAL_SILENCE_END:-1}"             # trailing silence (s) that ends an utterance
VAD_THRESHOLD="${VOICE_ADMIRAL_VAD_THRESHOLD:-2%}"        # sox silence threshold (percent of full scale)
MAX_UTTERANCE="${VOICE_ADMIRAL_MAX_UTTERANCE:-30}"        # hard cap on one utterance (seconds)
WHISPER_LANGUAGE="${VOICE_ADMIRAL_WHISPER_LANGUAGE:-en}"
DEBUG="${VOICE_ADMIRAL_DEBUG:-}"

WHISPER_MODEL="${VOICE_ADMIRAL_WHISPER_MODEL:-}"          # ggml model .bin
TTS_ASSETS="${VOICE_ADMIRAL_TTS_ASSETS_DIR:-}"            # --assets dir
TTS_DATA="${VOICE_ADMIRAL_TTS_DATA_DIR:-}"                # grammar data dir
RESPONSE_WAV="${VOICE_ADMIRAL_RESPONSE_WAV:-/tmp/response.wav}"
STATE_DIR="${VOICE_ADMIRAL_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/voice-admiral}"
NOTIFY_APP_NAME="${VOICE_ADMIRAL_NOTIFY_APP_NAME:-Voice Admiral}"

DEFAULT_SYSTEM_PROMPT='Your answer will be piped into a text-to-speech tool. Do not format the text with markdown or other types of formatting. The text-to-speech tool does, however, support expression control. Use it sparingly and only when it fits the conversation:
- Emotion: a leading tag sets the emotion for the whole line, e.g. "[joyful] We actually won the grant!". Recognised tags: [angry] [contemplative] [excited] [joyful] [mundane] [nervous] [sad] [stern] [surprised] [tender].
- Vocal events: inline tags insert a non-verbal beat anywhere, e.g. "We won <laugh> I can hardly believe it.". Recognised tags: <gasp> <giggle> <growl> <gulp> <laugh> <pause> <scoff> <sigh> <sob> <um>.
- Emphasis: triple parentheses stress a word or short phrase, e.g. "I told you (((never))) to open that door.".
Example: "[joyful] We actually won the grant <laugh> I can (((hardly))) believe it!"
Keep answers short and conversational; they are spoken, not read.'

PI_SYSTEM_PROMPT="${VOICE_ADMIRAL_PI_SYSTEM_PROMPT:-$DEFAULT_SYSTEM_PROMPT}"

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

require whisper-cli
require kitten-tts
require ffplay
require arecord
require sox
require pi

if [ -z "$WHISPER_MODEL" ] || [ ! -f "$WHISPER_MODEL" ]; then
    printf 'voice-admiral: VOICE_ADMIRAL_WHISPER_MODEL must point to a whisper ggml model file (got: %s)\n' "$WHISPER_MODEL" >&2
    exit 1
fi

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/voice-admiral.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

mkdir -p "$STATE_DIR"

WAKE_PHRASE_LC="$(printf '%s' "$WAKE_PHRASE" | lower)"
SLEEP_PHRASE_LC="$(printf '%s' "$SLEEP_PHRASE" | lower)"

# ---------------------------------------------------------------- output ---
speak() {
    # kitten-tts -> wav -> ffplay. When a notification text is given it is
    # shown after synthesis, just as speech begins.
    local text="$1"
    local notification="${2:-}"
    local out="$RESPONSE_WAV"
    [ -n "$out" ] || out="$work_dir/response.wav"
    local args=(--text "$text" --voice "$VOICE" --preset "$PRESET" --output "$out")
    [ -n "$TTS_ASSETS" ] && args+=(--assets "$TTS_ASSETS")
    [ -n "$TTS_DATA" ] && args+=(--data "$TTS_DATA")
    debug "speak: $text"
    if kitten-tts "${args[@]}" >/dev/null 2>&1; then
        if [ -n "$notification" ]; then
            notify "$notification"
        fi
        debug "speak: playing $out"
        ffplay -nodisp -autoexit -loglevel quiet "$out" 2>/dev/null || true
    else
        printf 'voice-admiral: kitten-tts failed for text: %s\n' "$text" >&2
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
    [ -s "$wav" ] || { debug "listen: no audio captured"; return 0; }
    transcript="$(transcribe "$wav")"
    debug "listen: transcript: ${transcript:-<empty>}"
    printf '%s\n' "$transcript"
}

transcribe() {
    # Transcribe a wav file and return the text on stdout.
    whisper-cli -m "$WHISPER_MODEL" -l "$WHISPER_LANGUAGE" -np -nt -t "${VOICE_ADMIRAL_WHISPER_THREADS:-$(nproc)}" "$wav" 2>/dev/null \
        | grep -v '^[[:space:]]*$' || true
}

listen_utterance() {
    # Wait for the user to start talking, then record until SILENCE_END seconds
    # of trailing silence (or max_seconds of total wait + speech, whichever
    # comes first) and return the transcription of the utterance on stdout.
    # Prints nothing when no utterance was detected.
    local max_seconds="$1"
    local wav="$work_dir/utterance.wav"
    local transcript
    debug "listen: waiting for utterance (max ${max_seconds}s, silence-end ${SILENCE_END}s)"
    rm -f "$wav"
    if ! sox -q -d -r 16000 -c 1 -b 16 "$wav" \
        trim 0 "$max_seconds" \
        silence 1 0.1 "$VAD_THRESHOLD" 1 "$SILENCE_END" "$VAD_THRESHOLD" \
        2>"$work_dir/sox.err"; then
        debug "listen: sox failed: $(<"$work_dir/sox.err")"
        sleep 1
        return 0
    fi
    # 16 kHz 16-bit mono is 32000 bytes/s; a header plus under 0.5 s of audio
    # means nothing worth transcribing was captured.
    if [ "$(wc -c <"$wav" 2>/dev/null || echo 0)" -lt 16000 ]; then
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
        debug "pi: asking: $text"
        answer="$(pi --print \
            --session-id "$session_id" \
            --append-system-prompt "$PI_SYSTEM_PROMPT" \
            -- "$text" 2>>"$STATE_DIR/pi.log" || true)"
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
    if [ -n "${text//[[:space:]]/}" ] \
        && [[ "$(printf '%s' "$text" | lower)" == *"$WAKE_PHRASE_LC"* ]]; then
        debug "wake phrase detected"
        conversation
    fi
done
