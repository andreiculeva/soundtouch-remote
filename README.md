# SoundTouch Remote

Android app + mini PC service for a Bose SoundTouch 10 whose preset buttons are driven by the
[bose-soundtouch-bridge](https://github.com/sandervg/homeassistant-bose-soundtouch-bridge)
Docker container (Bose's cloud shut down in May 2026).

```
phone app ──HTTP (LAN / WireGuard)──► mini PC: stremote.py (port 8098)
                                          ├─ edits PRESET_n_URL / BOSE_HOST in /opt/bose-soundtouch-bridge/presets.env
                                          │  and recreates the bridge container
                                          └─ talks to the speaker's local API (port 8090)
```

## App

- **Playing**: what's on, artwork, play/pause, previous/next, power, volume, mute, the six presets,
  AUX / Bluetooth, bass.
- **Presets**: name + stream link for each button, **Check** (http preferred over https, .pls/.m3u
  unpacked, HLS and web pages refused), station **search** (radio-browser.info), **Save & apply**
  (writes the bridge config, keeps a backup, restarts the bridge).
- **Speaker**: name, model, IP, MAC, firmware, Wi-Fi; rename; change the IP the bridge uses, or
  **find the speaker** on the network after it got a new address; the mini PC address
  (default `192.168.1.59:8098`).

Download `soundtouch-remote.apk` from the **latest** release.

## Mini PC service

`bash install-soundtouch-remote.sh` (from the latest release or `dist/`). It installs
`/opt/soundtouch-remote/stremote.py` as the systemd service `soundtouch-remote` on port 8098 and
opens that port in UFW for 192.168.1.0/24 and the WireGuard subnet only. No password, like the
Z906 controller; POSTs must be JSON, so web pages can't change anything.
It shares `/run/bose-ip-watch.lock` with the IP watcher, so the two never edit the config at once.

Logs: `journalctl -u soundtouch-remote -f`.

### API

| Call | |
|---|---|
| `GET /api/info` | version, bridge container state, speaker host |
| `GET /api/presets` | the six slots (`n`, `label`, `url`, `present`, `editable`) |
| `POST /api/presets` `{"slots":[{"n":1,"url":"…","label":"…"}]}` | check changed links, save, restart bridge |
| `POST /api/check` `{"url":"…"}` | check one link |
| `GET /api/search?q=` | radio-browser.info, MP3/AAC only, http first |
| `GET /api/speaker` | info, now playing, volume, bass, sources, Wi-Fi |
| `POST /api/speaker/key` `{"key":"PRESET_1"}` | POWER, PLAY_PAUSE, NEXT_TRACK, PREV_TRACK, MUTE, PRESET_1…6, … |
| `POST /api/speaker/volume` `{"value":30}` · `/bass` · `/source` `{"source":"AUX"}` · `/name` | |
| `POST /api/speaker/host` `{"host":"192.168.1.28"}` | point the bridge at a new IP (must answer as a SoundTouch) |
| `GET /api/discover` | scan the /24 for SoundTouch speakers |

## Development

- `bash tests/run_tests.sh` runs the service against two fake speakers and a fake docker.
- `bash server/build-installer.sh` rebuilds `dist/install-soundtouch-remote.sh` after changing `server/stremote.py`.
- The APK is built by GitHub Actions (`.github/workflows/build.yml`) and signed with the key in
  `android/keystore` so updates install over the previous version.
