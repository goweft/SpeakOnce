#!/usr/bin/env bash
# SpeakOnce installer - system deps, whisper.cpp (Vulkan), model, scripts, hotkeys.
set -euo pipefail

REPO="$(cd "$(dirname "$0")" && pwd)"
WHISPER_DIR="${SPEAKONCE_WHISPER_DIR:-$HOME/whisper.cpp}"
MODEL_NAME="${SPEAKONCE_MODEL_NAME:-small.en}"
BIN="$HOME/.local/bin"
PACKS="$HOME/.config/speakonce/packs"
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/speakonce/env"

say(){ printf '\n\033[1;36m==>\033[0m %s\n' "$*"; }

say "Installing system packages (needs sudo)"
sudo apt-get update -qq || true
sudo apt-get install -y build-essential cmake git curl python3 jq \
  xdotool pulseaudio-utils libvulkan-dev glslc spirv-headers spirv-tools vulkan-tools libnotify-bin

say "Building whisper.cpp with the Vulkan backend"
[ -d "$WHISPER_DIR" ] || git clone --depth 1 https://github.com/ggml-org/whisper.cpp "$WHISPER_DIR"
cmake -S "$WHISPER_DIR" -B "$WHISPER_DIR/build" -DGGML_VULKAN=ON -DCMAKE_BUILD_TYPE=Release
cmake --build "$WHISPER_DIR/build" -j"$(nproc)" --target whisper-cli whisper-server

say "Downloading the $MODEL_NAME model"
[ -f "$WHISPER_DIR/models/ggml-$MODEL_NAME.bin" ] || \
  ( cd "$WHISPER_DIR" && bash ./models/download-ggml-model.sh "$MODEL_NAME" )

say "Installing scripts and packs"
mkdir -p "$BIN" "$PACKS"
install -m 0755 "$REPO/bin/speakonce"       "$BIN/speakonce"
install -m 0755 "$REPO/bin/speakonce-clean" "$BIN/speakonce-clean"
cp -n "$REPO"/packs/*.txt "$PACKS"/ 2>/dev/null || true

say "Writing $CONF (so the hotkey command uses the same whisper dir and model)"
mkdir -p "$(dirname "$CONF")"
cat > "$CONF" <<EOT
# Written by setup.sh. Defaults for the speakonce command; env vars set in the
# shell override these (the := only fills unset variables).
: "\${SPEAKONCE_WHISPER:=$WHISPER_DIR/build/bin/whisper-cli}"
: "\${SPEAKONCE_MODEL:=$WHISPER_DIR/models/ggml-$MODEL_NAME.bin}"
: "\${SPEAKONCE_PACKS:=$PACKS}"
: "\${SPEAKONCE_CLEAN:=$BIN/speakonce-clean}"
EOT
case ":$PATH:" in *":$BIN:"*) ;; *) echo "   NOTE: add $BIN to your PATH";; esac

if command -v systemctl >/dev/null && systemctl --user show-environment >/dev/null 2>&1; then
  say "Installing the whisper-server user service (keeps the model loaded, so stopping a dictation is fast)"
  UNIT="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/speakonce-whisper.service"
  T=$(nproc); [ "$T" -gt 12 ] && T=12
  mkdir -p "$(dirname "$UNIT")"
  cat > "$UNIT" <<EOT
[Unit]
Description=SpeakOnce whisper-server (keeps the speech model loaded)

[Service]
ExecStart=$WHISPER_DIR/build/bin/whisper-server -m $WHISPER_DIR/models/ggml-$MODEL_NAME.bin --host 127.0.0.1 --port 8178 -t $T
Restart=on-failure

[Install]
WantedBy=default.target
EOT
  systemctl --user daemon-reload
  systemctl --user enable --now speakonce-whisper.service || true
else
  echo "   No systemd user session: speakonce will load the model on each dictation (slower, still works)."
fi

say "Verifying GPU transcription"
"$WHISPER_DIR/build/bin/whisper-cli" -m "$WHISPER_DIR/models/ggml-$MODEL_NAME.bin" \
  -f "$WHISPER_DIR/samples/jfk.wav" -np -nt 2>/dev/null | head -1 || true

if command -v xfconf-query >/dev/null && xfconf-query -c xfce4-keyboard-shortcuts -l >/dev/null 2>&1; then
  say "Binding XFCE hotkeys (F9 = raw, F10 = clean)"
  xfconf-query -c xfce4-keyboard-shortcuts -p "/commands/custom/F9"  -n -t string -s "$BIN/speakonce" 2>/dev/null || \
    xfconf-query -c xfce4-keyboard-shortcuts -p "/commands/custom/F9"  -s "$BIN/speakonce"
  xfconf-query -c xfce4-keyboard-shortcuts -p "/commands/custom/F10" -n -t string -s "$BIN/speakonce clean" 2>/dev/null || \
    xfconf-query -c xfce4-keyboard-shortcuts -p "/commands/custom/F10" -s "$BIN/speakonce clean"
  echo "   F9 -> dictate (raw),  F10 -> dictate + cleanup"
else
  echo "   NOT on XFCE (or no session bus). Bind two hotkeys yourself:"
  echo "     raw:   $BIN/speakonce"
  echo "     clean: $BIN/speakonce clean"
fi

say "Done. Focus a text field and press F9 to dictate."
echo "   Cleanup mode (F10) needs Ollama + a small instruct model:"
echo "     ollama pull qwen2.5-coder:7b   # or a lighter one: llama3.2:3b"
