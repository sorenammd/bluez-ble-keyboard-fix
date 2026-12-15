#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"

if [[ $EUID -ne 0 ]]; then
  echo "Please run as root (e.g. sudo $0)"
  exit 1
fi

echo "[1/4] Installing /etc/modprobe.d/btusb.conf..."
install -m 0644 "$REPO_DIR/configs/btusb.conf" /etc/modprobe.d/btusb.conf

echo "[2/4] Installing /etc/udev/rules.d/50-bluetooth-realtek-no-autosuspend.rules..."
install -m 0644 "$REPO_DIR/configs/50-bluetooth-realtek-no-autosuspend.rules" \
  /etc/udev/rules.d/50-bluetooth-realtek-no-autosuspend.rules

echo "[3/4] Updating /etc/bluetooth/main.conf and /etc/bluetooth/input.conf..."
if [[ -f /etc/bluetooth/main.conf ]]; then
  sed -i 's/^FastConnectable = true/#FastConnectable = false/' /etc/bluetooth/main.conf
  sed -i 's/^#ConnectionSupervisionTimeout=.*/ConnectionSupervisionTimeout=600/' /etc/bluetooth/main.conf
  sed -i 's/^#ReconnectAttempts=.*/ReconnectAttempts=7/' /etc/bluetooth/main.conf
  sed -i 's/^#ReconnectIntervals=.*/ReconnectIntervals=1,2,4,8,16,32,64/' /etc/bluetooth/main.conf
fi

if [[ -f /etc/bluetooth/input.conf ]]; then
  sed -i 's/^#IdleTimeout=.*/IdleTimeout=0/' /etc/bluetooth/input.conf
  sed -i 's/^UserspaceHID=persist/#UserspaceHID=true/' /etc/bluetooth/input.conf
fi

echo "[4/4] Reloading udev rules and restarting bluetooth..."
udevadm control --reload-rules
udevadm trigger
systemctl restart bluetooth

echo "Done. Reboot recommended if btusb was already loaded with enable_autosuspend=Y."
