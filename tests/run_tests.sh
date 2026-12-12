#!/bin/bash
# End-to-end test of server/stremote.py against fake speakers, a fake docker and a copy of the
# real presets.env. Usage: bash tests/run_tests.sh [path/to/presets.env]
set -u
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/bridge" "$T/data" "$T/bin"
if [ -n "${1:-}" ]; then cp "$1" "$T/bridge/presets.env"; else cat > "$T/bridge/presets.env" <<'ENV'

BOSE_HOST=192.168.1.28

PRESET_1_URL=http://radiorecord.hostingradio.ru/techouse96.aacp
PRESET_2_URL=http://live.radiohot.ro/8000/stream
PRESET_3_URL=http://streamer.radio.co/sa77aa975e/listen
PRESET_4_URL=
PRESET_5_URL=
PRESET_6_URL=

SYNC_PRESETS_ON_STARTUP=false
ENV
fi
sed -i 's/^BOSE_HOST=.*/BOSE_HOST=127.0.0.5/' "$T/bridge/presets.env"
printf 'services:\n  bose-soundtouch-bridge:\n    env_file:\n      - ./presets.env\n' > "$T/bridge/docker-compose.yml"
cat > "$T/bin/docker" <<'D'
#!/bin/bash
echo "$*" >> "$(dirname "$0")/docker.calls"
case "$1" in inspect) echo running;; compose) echo " Container bose-soundtouch-bridge  Started";; esac
D
chmod +x "$T/bin/docker"
SP=18090; APIP=18098
python3 tests/fake_speaker.py 127.0.0.5 $SP "$T/s5" & python3 tests/fake_speaker.py 127.0.0.6 $SP "$T/s6" &
BRIDGE_DIR="$T/bridge" DATA_DIR="$T/data" LOCK="$T/lock" DOCKER="$T/bin/docker" SPEAKER_PORT=$SP PORT=$APIP RB_BASE=http://127.0.0.5:$SP \
  python3 server/stremote.py > "$T/server.log" 2>&1 &
for i in $(seq 50); do [ -f "$T/s5" ] && [ -f "$T/s6" ] && curl -s -o /dev/null localhost:$APIP/api/info && break; sleep 0.1; done
export T APIP
python3 - <<'PY'
import json, os, urllib.request
T, P = os.environ["T"], os.environ["APIP"]
base = f"http://127.0.0.1:{P}"
fails = []
def call(path, body=None, ctype="application/json"):
    data = None if body is None else (json.dumps(body).encode() if ctype == "application/json" else body)
    req = urllib.request.Request(base + path, data=data, method="POST" if body is not None else "GET",
                                 headers={"Content-Type": ctype} if body is not None else {})
    try:
        with urllib.request.urlopen(req, timeout=60) as r: return r.status, json.load(r)
    except urllib.error.HTTPError as e: return e.code, json.load(e)
def check(name, cond, extra=""):
    print(("PASS " if cond else "FAIL ") + name + (f"  [{extra}]" if not cond and extra else ""))
    if not cond: fails.append(name)

c, j = call("/api/info"); check("info", c == 200 and j["bridge"] == "running" and j["host"] == "127.0.0.5", j)
c, j = call("/api/presets"); s = j["slots"]
check("presets read 3 urls", [x["url"] for x in s[:3]] == ["http://radiorecord.hostingradio.ru/techouse96.aacp","http://live.radiohot.ro/8000/stream","http://streamer.radio.co/sa77aa975e/listen"], s)
check("presets 4-6 empty+editable", all(x["url"] == "" and x["editable"] for x in s[3:]), s)
c, j = call("/api/speaker")
check("speaker state", c == 200 and j["reachable"] and j["name"] == "SoundTouch 10 andrei" and j["deviceId"] == "EC1127AE3220"
      and j["firmware"] == "27.0.6.46330.5043500" and j["volume"] == 25 and j["bass"]["min"] == -9
      and j["ssid"] == "TIM-Home" and j["signal"] == "Good" and j["nowPlaying"]["station"] == "Radio Hot Style"
      and [x["source"] for x in j["sources"]] == ["AUX", "BLUETOOTH"], j)
c, j = call("/api/speaker/volume", {"value": 40}); c2, j2 = call("/api/speaker"); check("set volume", c == 200 and j2["volume"] == 40, (j, j2.get("volume")))
c, j = call("/api/speaker/volume", {"value": 400}); c2, j2 = call("/api/speaker"); check("volume clamped", j2["volume"] == 100)
c, j = call("/api/speaker/bass", {"value": -4}); c2, j2 = call("/api/speaker"); check("set bass", j2["bass"]["value"] == -4)
c, j = call("/api/speaker/key", {"key": "PRESET_2"}); check("key ok", c == 200 and j["ok"])
c, j = call("/api/speaker/key", {"key": "REBOOT"}); check("bad key refused", c == 400)
c, j = call("/api/speaker/source", {"source": "AUX"}); c2, j2 = call("/api/speaker"); check("source AUX", j2["nowPlaying"]["source"] == "AUX")
c, j = call("/api/speaker/name", {"name": "Kitchen <Bose> & co"}); c2, j2 = call("/api/speaker"); check("rename (escaped)", j2["name"] == "Kitchen <Bose> & co", j2["name"])
c, j = call("/api/speaker/name", {"name": ""}); check("empty name refused", c == 400)
c, j = call("/api/speaker/volume", b"value=5", "application/x-www-form-urlencoded"); check("non-JSON POST refused (CSRF)", c == 415)
# presets save: one good local stream, one web page, one unchanged
c, j = call("/api/presets", {"slots": [
    {"n": 1, "url": "http://radiorecord.hostingradio.ru/techouse96.aacp", "label": "Tech House"},
    {"n": 4, "url": "http://127.0.0.5:18090/stream.mp3", "label": "Test stream"},
    {"n": 5, "url": "http://127.0.0.5:18090/page", "label": "Page"}]})
r = j["results"]
check("save: unchanged slot", r["1"]["ok"] and r["1"].get("unchanged"))
check("save: good stream accepted", r["4"]["ok"] and r["4"]["url"] == "http://127.0.0.5:18090/stream.mp3", r["4"])
check("save: web page refused", not r["5"]["ok"], r["5"])
check("save: applied + bridge recreated", j["applied"] and j["bridge_ok"])
env = open(f"{T}/bridge/presets.env").read()
check("presets.env: slot 4 written, others intact", "PRESET_4_URL=http://127.0.0.5:18090/stream.mp3" in env and "PRESET_2_URL=http://live.radiohot.ro/8000/stream" in env and "PRESET_5_URL=\n" in env and "SYNC_PRESETS_ON_STARTUP=false" in env, env)
check("backup created", any(f.startswith("presets.env.bak-presets-ui-") for f in os.listdir(f"{T}/bridge")))
c, j = call("/api/presets"); check("labels kept", j["slots"][0]["label"] == "Tech House" and j["slots"][3]["label"] == "Test stream" and j["slots"][4]["label"] == "", [x["label"] for x in j["slots"]])
# bridge playback over UPnP: preset 2's link -> preset 2, shown with its name
up = urllib.request.Request("http://127.0.0.5:18090/select", method="POST",
    data=b'<ContentItem source="UPNP" location="http://live.radiohot.ro/8000/stream"></ContentItem>')
urllib.request.urlopen(up, timeout=5).read()
call("/api/presets", {"slots": [{"n": 2, "url": "http://live.radiohot.ro/8000/stream", "label": "Hotstyle"}]})
c, j = call("/api/speaker"); np = j["nowPlaying"]
check("playing preset detected", np["preset"] == 2 and np["station"] == "Hotstyle" and np["track"] == "" and np["location"].endswith("/8000/stream"), np)
import time; time.sleep(1.5)
c, j = call("/api/speaker"); check("station logo found via radio-browser", j["nowPlaying"]["art"] == "http://127.0.0.5:18090/logo.png", j["nowPlaying"])
c, j = call("/api/presets"); check("logos in preset list", j["slots"][1]["art"].endswith("/logo.png") and j["slots"][0]["art"] == "", [x["art"] for x in j["slots"]])
check("logo cache saved", "radiohot" in open(f"{T}/data/art.json").read())
urllib.request.urlopen(urllib.request.Request("http://127.0.0.5:18090/select", method="POST",
    data=b'<ContentItem source="UPNP" location="http://other.example/x"></ContentItem>'), timeout=5).read()
c, j = call("/api/speaker"); check("unknown link = no preset", j["nowPlaying"]["preset"] == 0 and j["nowPlaying"]["station"] == "", j["nowPlaying"])
c, j = call("/api/discover"); ips = sorted(x["ip"] for x in j["speakers"])
check("discover finds both fakes", ips == ["127.0.0.5", "127.0.0.6"] and any(x["current"] for x in j["speakers"]), j)
c, j = call("/api/speaker/host", {"host": "127.0.0.7"}); check("host change to dead IP refused", c == 400, j)
c, j = call("/api/speaker/host", {"host": "not-an-ip"}); check("bad IP refused", c == 400)
c, j = call("/api/speaker/host", {"host": "127.0.0.6"})
env = open(f"{T}/bridge/presets.env").read()
check("host change ok", c == 200 and j["changed"] and j["bridge_ok"] and "BOSE_HOST=127.0.0.6" in env, (j, env[:40]))
c, j = call("/api/info"); check("info shows new host", j["host"] == "127.0.0.6")
calls = open(f"{T}/bin/docker.calls").read().count("compose up -d --force-recreate")
check("bridge recreated exactly twice (save + host)", calls == 2, calls)  # label-only save: no restart
c, j = call("/api/speaker/host", {"host": "127.0.0.6"}); check("same host = no restart", c == 200 and not j["changed"])
print(f"\n{'ALL PASSED' if not fails else str(len(fails)) + ' FAILED: ' + ', '.join(fails)}")
PY
