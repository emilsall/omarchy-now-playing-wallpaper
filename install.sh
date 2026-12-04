#!/bin/bash
# install.sh — Set up the Now Playing Wallpaper plugin's background service.
#
# Run once after `omarchy plugin add`. Installs missing Arch packages (when
# invoked with --install-deps, through a polkit password prompt), a systemd
# user service that watches music playback, and a theme-set hook that keeps
# the restorable wallpaper reference current.
#
# With --check it only reports whether dependencies are missing and changes
# nothing; the bar widget runs that on load and installs only when the user
# clicks the setup button in its panel.
#
# Exit codes:
#   0  service installed (or already present and refreshed); --check: ready
#   2  dependencies missing and --install-deps was not given
#   1  dependency installation canceled/failed, or other setup failure
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ID="$(basename "$PLUGIN_DIR")"
SERVICE_NAME="omarchy-now-playing-wallpaper.service"
SERVICE_DIR="$HOME/.config/systemd/user"

INSTALL_DEPS=false
CHECK_ONLY=false
for arg in "$@"; do
  case "$arg" in
    --install-deps) INSTALL_DEPS=true ;;
    --check) CHECK_ONLY=true ;;
    --help) echo "Usage: install.sh [--install-deps | --check]"; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

# Ordered dependency list: command, Arch package.
DEP_CMDS=(playerctl jq magick curl)
DEP_PKGS=(playerctl jq imagemagick curl)

missing_cmds=()
missing_pkgs=()
check_deps() {
  missing_cmds=()
  missing_pkgs=()
  for i in "${!DEP_CMDS[@]}"; do
    local cmd="${DEP_CMDS[$i]}"
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing_cmds+=("$cmd")
      missing_pkgs+=("${DEP_PKGS[$i]}")
    fi
  done
}

check_deps

if [[ "$CHECK_ONLY" == "true" ]]; then
  if (( ${#missing_cmds[@]} > 0 )); then
    echo "Missing dependencies: ${missing_cmds[*]}" >&2
    exit 2
  fi
  echo "All dependencies present"
  exit 0
fi

echo "Installing Now Playing Wallpaper ($PLUGIN_ID)"

if (( ${#missing_cmds[@]} > 0 )); then
  if [[ "$INSTALL_DEPS" == "false" ]]; then
    # Single clean line the panel can display.
    echo "Missing dependencies: ${missing_cmds[*]}" >&2
    exit 2
  fi

  echo "Requesting authorization to install: ${missing_pkgs[*]}"
  # pkexec triggers Omarchy's polkit agent (graphical password prompt).
  if ! pkexec omarchy pkg add "${missing_pkgs[@]}"; then
    echo "Dependency installation was canceled or failed." >&2
    exit 1
  fi

  check_deps
  if (( ${#missing_cmds[@]} > 0 )); then
    echo "Dependencies still missing after install: ${missing_cmds[*]}" >&2
    exit 1
  fi
  echo "Dependencies installed."
fi

# Install theme-set hook (keeps the restorable wallpaper reference current)
omarchy hook install theme-set "$PLUGIN_DIR/now-playing-wallpaper-theme-hook.sh"
echo "Theme-set hook installed"

# Install the systemd user service last. The bar widget treats an existing
# unit file as "installed", so the file only appears (atomically) right before
# it is enabled: an install interrupted earlier — e.g. by a shell restart,
# which kills the widget's installer — leaves no unit and is retried on the
# next widget load.
mkdir -p "$SERVICE_DIR"
sed "s|%h/.config/omarchy/plugins/emilsall.now-playing-wallpaper|%h/.config/omarchy/plugins/$PLUGIN_ID|" \
  "$PLUGIN_DIR/$SERVICE_NAME" > "$SERVICE_DIR/.$SERVICE_NAME.tmp"
mv "$SERVICE_DIR/.$SERVICE_NAME.tmp" "$SERVICE_DIR/$SERVICE_NAME"

systemctl --user daemon-reload
systemctl --user enable --now "$SERVICE_NAME"
echo "Service installed and started: $SERVICE_NAME"

echo ""
echo "Done. Enable the bar widget if it is not already visible:"
echo ""
echo "  omarchy plugin enable $PLUGIN_ID"
echo ""
echo "Then click the disc-album icon in the bar to open settings."
