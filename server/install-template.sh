#!/bin/bash
# SoundTouch Remote - installer for the mini PC service (Ubuntu, culev).
# Run:  bash ~/Downloads/install-soundtouch-remote.sh     (asks for your sudo password once)
# Safe to run again: it updates the service and keeps the preset names.
# Installs: /opt/soundtouch-remote/stremote.py, systemd service "soundtouch-remote" (port 8098),
#           UFW rule for port 8098 (home network + WireGuard only).
# Logs:     journalctl -u soundtouch-remote -f
# Remove:   sudo systemctl disable --now soundtouch-remote
#           sudo rm -r /opt/soundtouch-remote /etc/systemd/system/soundtouch-remote.service
sudo bash <<'INSTALL'
set -uo pipefail
PORT=8098
BRIDGE=/opt/bose-soundtouch-bridge
STAMP=$(date +%F-%H%M%S)
LOG=/root/soundtouch-remote-install-$STAMP.log
exec > >(tee -a "$LOG") 2>&1
fail() { echo; echo "!! $*"; echo "Full log: $LOG"; exit 1; }

echo "== 1/5 Checks =="
grep -rqsE 'PRESET_[1-6]_URL' "$BRIDGE" || fail "No PRESET_x_URL settings in $BRIDGE. Nothing was changed."
if ss -ltnH "sport = :$PORT" | grep -q . && ! systemctl is-active --quiet soundtouch-remote; then
  fail "Port $PORT is used by something else: $(ss -ltnpH "sport = :$PORT" | grep -o 'users:(("[^"]*' | cut -d'"' -f2). Nothing was changed."
fi
command -v docker >/dev/null || fail "docker not found. Nothing was changed."
echo "Bridge folder OK, port $PORT free"

echo "== 2/5 Installing the service =="
mkdir -p /opt/soundtouch-remote /var/lib/soundtouch-remote
cat > /opt/soundtouch-remote/stremote.py <<'PYEOF'
