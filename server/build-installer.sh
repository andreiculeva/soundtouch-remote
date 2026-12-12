#!/bin/bash
# Builds dist/install-soundtouch-remote.sh: the installer with stremote.py embedded.
set -e
cd "$(dirname "$0")/.."
mkdir -p dist
{ cat server/install-template.sh; cat server/stremote.py; cat server/install-template-tail.sh; } > dist/install-soundtouch-remote.sh
chmod +x dist/install-soundtouch-remote.sh
bash -n dist/install-soundtouch-remote.sh
! grep -qx 'PYEOF' server/stremote.py
echo "built dist/install-soundtouch-remote.sh"
