PYEOF
chmod 755 /opt/soundtouch-remote/stremote.py
python3 -m py_compile /opt/soundtouch-remote/stremote.py || fail "Python couldn't load the service."
cat > /etc/systemd/system/soundtouch-remote.service <<UNIT
[Unit]
Description=SoundTouch Remote (presets + speaker API for the Android app)
After=network-online.target docker.service
Wants=network-online.target

[Service]
Environment=PORT=$PORT
Environment=BRIDGE_DIR=$BRIDGE
ExecStart=/usr/bin/python3 /opt/soundtouch-remote/stremote.py
Restart=on-failure
RestartSec=5
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=full

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable soundtouch-remote >/dev/null 2>&1
systemctl restart soundtouch-remote

echo "== 3/5 Firewall (home network + WireGuard only) =="
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow from 192.168.1.0/24 to any port $PORT proto tcp comment 'SoundTouch Remote (LAN)' >/dev/null
  ufw allow from 10.253.83.0/24 to any port $PORT proto tcp comment 'SoundTouch Remote (VPN)' >/dev/null
  echo "UFW: port $PORT allowed from 192.168.1.0/24 and 10.253.83.0/24"
else
  echo "UFW not active, nothing to do"
fi

echo "== 4/5 Bridge =="
echo "Bridge container: $(docker inspect --format '{{.State.Status}}' bose-soundtouch-bridge 2>/dev/null || echo 'not found')"

echo "== 5/5 Checking =="
OK=0
for i in $(seq 1 15); do curl -s -m 2 -o /dev/null http://127.0.0.1:$PORT/api/info && { OK=1; break; }; sleep 1; done
echo
echo "=================================================================="
if [ "$OK" = 1 ]; then
  echo " SoundTouch Remote is running: http://192.168.1.59:$PORT/api/info"
  echo " $(curl -s -m 3 http://127.0.0.1:$PORT/api/info)"
  echo " In the app, the mini PC address is: 192.168.1.59:$PORT (the default)"
else
  echo " !! The service didn't answer. Last log lines:"
  journalctl -u soundtouch-remote -n 20 --no-pager
fi
echo " Log of this run: $LOG"
echo "=================================================================="
INSTALL
