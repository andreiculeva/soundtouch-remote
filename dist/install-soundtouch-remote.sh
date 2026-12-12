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
#!/usr/bin/env python3
"""SoundTouch Remote - mini PC service for the Bose SoundTouch preset bridge.

JSON API used by the Android app (no password: home network + WireGuard only).
- Presets: reads/writes PRESET_1_URL..PRESET_6_URL in the bridge's config, checks each link
  (http preferred over https, .pls/.m3u unpacked, HLS and web pages refused), then recreates
  the bridge container. Names are kept in DATA_DIR/labels.json.
- Speaker: talks to the speaker's local Web API on port 8090 (now playing, volume, bass,
  keys, source, name) and can point the bridge at a new speaker IP (BOSE_HOST) or find
  the speaker on the LAN.
Standard library only. Runs as a systemd service on the mini PC.
"""
import fcntl
import glob
import http.client
import ipaddress
import json
import os
import re
import shutil
import socket
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.sax.saxutils import escape

VERSION = "1.2.0"
BRIDGE_DIR = os.environ.get("BRIDGE_DIR", "/opt/bose-soundtouch-bridge")
PORT = int(os.environ.get("PORT", "8098"))
DATA_DIR = os.environ.get("DATA_DIR", "/var/lib/soundtouch-remote")
LOCK = os.environ.get("LOCK", "/run/bose-ip-watch.lock")  # shared with bose-ip-watch.sh
DOCKER = os.environ.get("DOCKER", "docker")
SPEAKER_PORT = int(os.environ.get("SPEAKER_PORT", "8090"))
BRIDGE_CONTAINER = os.environ.get("BRIDGE_CONTAINER", "bose-soundtouch-bridge")
UA = f"SoundTouchRemote/{VERSION}"
SAVE_LOCK = threading.Lock()
KEEP_BACKUPS = 10

PLAYLIST_TYPES = {
    "audio/x-mpegurl", "audio/mpegurl", "application/x-mpegurl",
    "audio/x-scpls", "audio/scpls", "application/pls+xml",
}
HLS_TYPES = {"application/vnd.apple.mpegurl"}
RB_HOSTS = ["de1.api.radio-browser.info", "fi1.api.radio-browser.info",
            "nl1.api.radio-browser.info", "at1.api.radio-browser.info",
            "de2.api.radio-browser.info"]
RB_BASE = os.environ.get("RB_BASE", "")  # tests: point at one fake radio-browser


# ---------------------------------------------------------------- config file
def line_re(key):
    return re.compile(
        r'^(?P<pre>[ \t]*(?:-[ \t]*)?)(?P<lq>["\']?)(?P<key>' + key + r')'
        r'[ \t]*(?P<sep>[=:])(?P<val>[^\r\n]*?)[ \t]*$', re.M)


def parse_val(m):
    val = m["val"]
    if m["lq"] and val.endswith(m["lq"]):
        val = val[:-1]
    val = val.strip()
    if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
        val = val[1:-1]
    return val


def candidate_files():
    files = []
    for pat in ("*.env", "*.yml", "*.yaml"):
        files += glob.glob(os.path.join(BRIDGE_DIR, pat))
    dotenv = os.path.join(BRIDGE_DIR, ".env")
    if os.path.isfile(dotenv):
        files.append(dotenv)
    return sorted(set(files))


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def find_config():
    """The file holding the actual PRESET_n_URL values (not ${VAR} references)."""
    best, best_score = None, 0
    for path in candidate_files():
        text = read(path)
        score = 0
        for n in range(1, 7):
            m = line_re(f"PRESET_{n}_URL").search(text)
            if m and not parse_val(m).startswith("${"):
                score += 1
        if score > best_score:
            best, best_score = path, score
    if not best:
        raise RuntimeError(f"No PRESET_n_URL settings found in {BRIDGE_DIR}")
    return best, read(best)


def bose_host():
    for path in candidate_files():
        m = line_re("BOSE_HOST").search(read(path))
        if m:
            v = parse_val(m)
            if re.fullmatch(r"[A-Za-z0-9.\-]+", v):
                return v
    return None


def build_line(m, url):
    if m["sep"] == ":":
        return f'{m["pre"]}{m["key"]}: "{url}"'
    old = m["val"]
    lq = m["lq"]
    if lq and old.endswith(lq):
        old = old[:-1]
    old = old.strip()
    q = old[0] if len(old) >= 2 and old[0] == old[-1] and old[0] in "\"'" else ""
    return f'{m["pre"]}{lq}{m["key"]}={q}{url}{q}{lq}'


def slots_from(text):
    out = {}
    for n in range(1, 7):
        m = line_re(f"PRESET_{n}_URL").search(text)
        if not m:
            out[n] = {"present": False, "editable": False, "url": ""}
        else:
            v = parse_val(m)
            out[n] = {"present": True, "editable": not v.startswith("${"), "url": v}
    return out


def atomic_write(path, text):
    st = os.stat(path) if os.path.exists(path) else None
    tmp = f"{path}.tmp-presets-ui"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    if st:
        os.chmod(tmp, st.st_mode & 0o7777)
        try:
            os.chown(tmp, st.st_uid, st.st_gid)
        except PermissionError:
            pass
    os.replace(tmp, path)


def backup(path):
    shutil.copy2(path, f"{path}.bak-presets-ui-{time.strftime('%Y%m%d-%H%M%S')}")
    olds = sorted(glob.glob(f"{path}.bak-presets-ui-*"))
    for old in olds[:-KEEP_BACKUPS]:
        os.remove(old)


class FileLock:
    def __enter__(self):
        try:
            self.f = open(LOCK, "a")
        except OSError:
            os.makedirs(DATA_DIR, exist_ok=True)
            self.f = open(os.path.join(DATA_DIR, "lock"), "a")
        fcntl.flock(self.f, fcntl.LOCK_EX)
        return self

    def __exit__(self, *a):
        fcntl.flock(self.f, fcntl.LOCK_UN)
        self.f.close()


def recreate_bridge():
    try:
        p = subprocess.run([DOCKER, "compose", "up", "-d", "--force-recreate"],
                           cwd=BRIDGE_DIR, capture_output=True, text=True, timeout=180)
        out = (p.stdout + p.stderr).strip().splitlines()[-6:]
        return p.returncode == 0, "\n".join(out)
    except Exception as e:  # noqa: BLE001
        return False, str(e)


# ---------------------------------------------------------------- labels

def labels_path():
    return os.path.join(DATA_DIR, "labels.json")


def load_labels():
    try:
        with open(labels_path(), encoding="utf-8") as f:
            return {int(k): str(v) for k, v in json.load(f).items()}
    except (FileNotFoundError, ValueError):
        return {}


def save_labels(labels):
    os.makedirs(DATA_DIR, exist_ok=True)
    tmp = labels_path() + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump({str(k): v for k, v in labels.items()}, f, ensure_ascii=False, indent=1)
    os.replace(tmp, labels_path())


# ---------------------------------------------------------------- stream checks

class LinkError(Exception):
    pass


def clean_url(u):
    u = (u or "").strip()
    if not u:
        return ""
    if not re.match(r"^https?://", u, re.I):
        raise LinkError("The link must start with http:// or https://")
    u = u.split("#", 1)[0]
    if re.search(r"[\s\"'\\$`<>{}|^]", u) or any(ord(c) < 32 for c in u):
        raise LinkError("The link contains characters that aren't allowed (spaces, quotes, $ …).")
    if len(u) > 600:
        raise LinkError("The link is too long.")
    return u


def fetch(url, timeout=8):
    """GET the start of url. Returns (final_url, content_type, first_bytes)."""
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Icy-MetaData": "0"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            ctype = (r.headers.get("Content-Type") or "").split(";")[0].strip().lower()
            return r.geturl(), ctype, r.read(8192)
    except http.client.BadStatusLine as e:
        if "ICY" in str(e):  # old SHOUTcast servers answer "ICY 200 OK"
            return url, "audio/icy", b""
        raise


def classify(url):
    final, ctype, body = fetch(url)
    text = body.decode("utf-8", "replace")
    path = urllib.parse.urlsplit(final).path.lower()
    head = text.lstrip()[:200].lower()
    if ctype in HLS_TYPES or path.endswith(".m3u8") or "#ext-x-" in text.lower():
        return "hls", final, ctype, text
    if ctype in PLAYLIST_TYPES or path.endswith((".m3u", ".pls")) or head.startswith(("[playlist]", "#extm3u")):
        return "playlist", final, ctype, text
    if ctype.startswith("audio/") or ctype == "application/ogg":
        return "stream", final, ctype, text
    if ctype in ("text/html", "application/xhtml+xml") or head.startswith(("<!doctype", "<html")):
        return "html", final, ctype, text
    if ctype in ("application/octet-stream", ""):
        return "maybe", final, ctype, text
    return "unknown", final, ctype, text


def first_url_in_playlist(text):
    for line in text.splitlines():
        line = line.strip()
        m = re.match(r"^File\d+\s*=\s*(\S+)", line, re.I)
        if m:
            return m.group(1)
        if re.match(r"^https?://", line, re.I):
            return line
    return None


def describe_error(e):
    if isinstance(e, urllib.error.HTTPError):
        return f"the server answered {e.code}"
    if isinstance(e, urllib.error.URLError):
        return str(e.reason)
    return str(e) or e.__class__.__name__


def check_one(url):
    """Classify url, following one playlist level. Returns (kind, final, ctype, notes)."""
    notes = []
    kind, final, ctype, text = classify(url)
    if kind == "playlist":
        inner = first_url_in_playlist(text)
        if not inner:
            raise LinkError("That playlist file has no stream link inside.")
        inner = clean_url(inner)
        notes.append("It was a playlist file, so I used the stream link inside it.")
        url = inner
        kind, final, ctype, text = classify(url)
    return url, kind, final, ctype, notes


def http_variant(u):
    return "http://" + u.split("://", 1)[1]


def probe(raw):
    """Validate a pasted link. Returns dict(ok, url, note, warn)."""
    try:
        url = clean_url(raw)
    except LinkError as e:
        return {"ok": False, "error": str(e)}
    if not url:
        return {"ok": True, "url": "", "note": "Slot will be empty."}

    err = None
    try:
        url, kind, final, ctype, notes = check_one(url)
    except LinkError as e:
        return {"ok": False, "error": str(e)}
    except Exception as e:  # noqa: BLE001 - network errors of all kinds
        kind, final, ctype, notes, err = "error", url, "", [], e

    if kind == "html":
        return {"ok": False, "error": "That's a web page, not a stream. Look for the direct "
                "stream link (often ends in .mp3, .aac, /stream or /listen), or use search."}
    if kind == "hls":
        return {"ok": False, "error": "That's an HLS (.m3u8) stream, which the Bose can't play. "
                "Look for an MP3 or AAC link instead, or use search."}

    # The SoundTouch fails on many https streams: prefer an http version when one exists.
    if final.lower().startswith("https://"):
        alt_sources = [final] + ([url] if url != final and url.lower().startswith("https://") else [])
        for src in alt_sources:
            alt = http_variant(src)
            try:
                _, akind, afinal, _, anotes = check_one(alt)
            except Exception:  # noqa: BLE001
                continue
            if akind in ("stream", "maybe") and afinal.lower().startswith("http://"):
                notes = notes + anotes + ["Switched to the http:// version (the Bose can't play most https streams)."]
                return {"ok": True, "url": alt, "note": " ".join(notes) or "Looks good.", "warn": False}
        if kind == "error":
            return {"ok": False, "error": f"Couldn't open the link: {describe_error(err)}"}
        notes.append("Only an https:// version exists. The Bose often refuses those, so test it with ▶ Play after saving.")
        return {"ok": True, "url": url, "note": " ".join(notes), "warn": True}

    if kind == "error":
        return {"ok": False, "error": f"Couldn't open the link: {describe_error(err)}"}
    if url.lower().startswith("http://") and final.lower().startswith("https://"):
        notes.append("Warning: this link redirects to https, which the Bose may refuse.")
        return {"ok": True, "url": url, "note": " ".join(notes), "warn": True}
    if kind == "stream":
        notes.append("Looks good (SHOUTcast stream)." if ctype == "audio/icy" else f"Looks good ({ctype}).")
        return {"ok": True, "url": url, "note": " ".join(notes), "warn": False}
    if kind == "maybe":
        notes.append("Reachable, but the server doesn't say it's audio. Test it with ▶ Play after saving.")
        return {"ok": True, "url": url, "note": " ".join(notes), "warn": True}
    notes.append(f"Reachable, but it reports type '{ctype}', which may not be audio. Test with ▶ Play after saving.")
    return {"ok": True, "url": url, "note": " ".join(notes), "warn": True}


# ---------------------------------------------------------------- actions

def get_state():
    path, text = find_config()
    labels = load_labels()
    slots = slots_from(text)
    return {
        "file": path,
        "bose_host": bose_host(),
        "slots": [dict(n=n, label=labels.get(n, ""), art=preset_art(slots[n]["url"], labels.get(n, "")), **slots[n])
                  for n in range(1, 7)],
    }


def save(slots_in):
    labels = load_labels()
    _, text0 = find_config()
    current = slots_from(text0)
    results, pending = {}, {}

    # 1) check new links (slow network work, done before taking the lock)
    for s in slots_in:
        n = int(s.get("n", 0))
        if n not in range(1, 7):
            continue
        label = str(s.get("label", ""))[:60].strip()
        raw = str(s.get("url", "")).strip()
        cur = current[n]
        if not cur["present"] or not cur["editable"]:
            results[n] = {"ok": False, "error": "This slot isn't editable here."}
            continue
        if raw == cur["url"]:
            results[n] = {"ok": True, "url": raw, "note": "Unchanged.", "warn": False, "unchanged": True}
            labels[n] = label
            continue
        r = probe(raw)
        results[n] = r
        if r.get("ok"):
            pending[n] = r["url"]
            labels[n] = label

    # 2) write + recreate under the shared lock
    applied, bridge_ok, bridge_out = False, True, ""
    with SAVE_LOCK, FileLock():
        path, text = find_config()
        new = text
        for n, url in pending.items():
            rx = line_re(f"PRESET_{n}_URL")
            new = rx.sub(lambda m, u=url: build_line(m, u), new, count=1)
        if new != text:
            backup(path)
            atomic_write(path, new)
            applied = True
            bridge_ok, bridge_out = recreate_bridge()
    save_labels(labels)
    return {"results": {str(k): v for k, v in results.items()}, "applied": applied,
            "bridge_ok": bridge_ok, "bridge_out": bridge_out, "state": get_state()}


def rb_get(path, timeout=6):
    bases = [RB_BASE] if RB_BASE else [f"https://{h}" for h in RB_HOSTS]
    for b in bases:
        try:
            with urllib.request.urlopen(urllib.request.Request(b + path, headers={"User-Agent": UA}),
                                        timeout=timeout) as r:
                return json.load(r)
        except Exception:  # noqa: BLE001
            continue
    raise RuntimeError("Station search (radio-browser.info) isn't reachable right now.")


def search(q):
    params = urllib.parse.urlencode({"name": q, "limit": 40, "hidebroken": "true",
                                     "order": "clickcount", "reverse": "true"})
    data = rb_get(f"/json/stations/search?{params}")
    out = []
    for s in data:
        codec = (s.get("codec") or "").upper()
        url = (s.get("url_resolved") or s.get("url") or "").strip()
        if not url or not ("MP3" in codec or "AAC" in codec) or ".m3u8" in url.lower():
            continue
        out.append({"name": (s.get("name") or "").strip()[:80], "url": url, "codec": codec,
                    "bitrate": s.get("bitrate") or 0, "country": s.get("countrycode") or "",
                    "https": url.lower().startswith("https://")})
    out.sort(key=lambda x: x["https"])  # http first; stable keeps popularity order
    return out[:25]


# ---------------------------------------------------------------- bridge
def bridge_status():
    try:
        p = subprocess.run([DOCKER, "inspect", "--format", "{{.State.Status}}", BRIDGE_CONTAINER],
                           capture_output=True, text=True, timeout=10)
        if p.returncode != 0:
            return "missing"
        return p.stdout.strip() or "unknown"
    except Exception:  # noqa: BLE001
        return "unknown"


def set_bose_host(host):
    """Point the bridge at a new speaker IP: rewrite BOSE_HOST and recreate the bridge."""
    with SAVE_LOCK, FileLock():
        target = None
        for path in candidate_files():
            text = read(path)
            m = line_re("BOSE_HOST").search(text)
            if m and not parse_val(m).startswith("${"):
                target = (path, text, m)
                break
        if not target:
            raise RuntimeError(f"No BOSE_HOST setting found in {BRIDGE_DIR}")
        path, text, m = target
        if parse_val(m) == host:
            return {"changed": False, "bridge_ok": True, "bridge_out": ""}
        new = text[:m.start()] + build_line(m, host) + text[m.end():]
        backup(path)
        atomic_write(path, new)
        ok, out = recreate_bridge()
        return {"changed": True, "bridge_ok": ok, "bridge_out": out}


# ---------------------------------------------------------------- speaker
class SpeakerError(Exception):
    pass


def speaker_url(path, host=None):
    host = host or bose_host()
    if not host:
        raise SpeakerError("BOSE_HOST isn't set in the bridge config")
    return f"http://{host}:{SPEAKER_PORT}{path}"


def sp_get(path, host=None, timeout=3):
    try:
        with urllib.request.urlopen(urllib.request.Request(speaker_url(path, host), headers={"User-Agent": UA}),
                                    timeout=timeout) as r:
            return ET.fromstring(r.read())
    except SpeakerError:
        raise
    except ET.ParseError as e:
        raise SpeakerError(f"speaker sent an invalid answer for {path}") from e
    except Exception as e:  # noqa: BLE001
        raise SpeakerError(f"speaker not reachable ({describe_error(e)})") from e


def sp_post(path, xml, host=None, timeout=4):
    req = urllib.request.Request(speaker_url(path, host), data=xml.encode(), method="POST",
                                 headers={"Content-Type": "application/xml", "User-Agent": UA})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read()
    except Exception as e:  # noqa: BLE001
        raise SpeakerError(f"speaker refused or not reachable ({describe_error(e)})") from e
    if b"<errors" in body:
        try:
            err = ET.fromstring(body).find("error")
            msg = (err.text or err.get("name") or "error").strip() if err is not None else "error"
        except ET.ParseError:
            msg = "error"
        raise SpeakerError(f"speaker said: {msg}")
    return body


def _t(el, path, default=""):
    if el is None:
        return default
    x = el.find(path)
    return (x.text or "").strip() if x is not None and x.text else default


def speaker_info(host=None):
    info = sp_get("/info", host)
    firmware = ""
    for c in info.findall("./components/component"):
        if _t(c, "componentCategory") == "SCM":
            firmware = _t(c, "softwareVersion")
    if not firmware:
        firmware = _t(info, "./components/component/softwareVersion")
    mac, ip = "", ""
    for n in info.findall("networkInfo"):
        mac = mac or _t(n, "macAddress")
        ip = ip or _t(n, "ipAddress")
    return {"deviceId": info.get("deviceID", ""), "name": _t(info, "name"), "type": _t(info, "type"),
            "firmware": firmware.split(" ")[0], "mac": mac, "ip": ip or (host or bose_host() or "")}


def speaker_network(host=None):
    try:
        root = sp_get("/networkInfo", host)
    except SpeakerError:
        return {}
    for i in root.iter("interface"):
        if i.get("type", "").upper().startswith("WIFI") or i.get("ssid"):
            sig = i.get("signal", "")
            return {"ssid": i.get("ssid", ""), "signal": sig.replace("_SIGNAL", "").replace("_", " ").title(),
                    "frequencyMHz": int(i.get("frequencyKHz", "0") or 0) // 1000}
    return {}


def now_playing(host=None):
    np = sp_get("/now_playing", host)
    src = np.get("source", "")
    ci = np.find("ContentItem")
    art = np.find("art")
    status = _t(np, "playStatus")
    return {
        "source": src,
        "standby": src == "STANDBY",
        "item": _t(ci, "itemName") if ci is not None else "",
        "station": _t(np, "stationName"),
        "track": _t(np, "track"),
        "artist": _t(np, "artist"),
        "album": _t(np, "album"),
        "art": (art.text or "").strip() if art is not None and art.text and art.get("artImageStatus") == "IMAGE_PRESENT" else "",
        "playStatus": status.replace("_STATE", "").lower(),
        "location": ci.get("location", "") if ci is not None else "",
    }


# ---------------------------------------------------------------- station logos
ART_LOCK = threading.Lock()
ART_RETRY_S = 24 * 3600  # look again a day after a miss
_art_busy = set()


def _art_file():
    return os.path.join(DATA_DIR, "art.json")


def _art_load():
    try:
        with open(_art_file(), encoding="utf-8") as f:
            d = json.load(f)
            return d if isinstance(d, dict) else {}
    except (FileNotFoundError, ValueError):
        return {}


def _art_lookup(url, label):
    """Find a station logo on radio-browser.info: by stream link, else by name on the same host."""
    fav = ""
    try:
        for st in rb_get("/json/stations/byurl?" + urllib.parse.urlencode({"url": url})) or []:
            if st.get("favicon"):
                fav = st["favicon"]
                break
        if not fav and label:
            host = urllib.parse.urlsplit(url).hostname or ""
            q = urllib.parse.urlencode({"name": label, "limit": 30})
            for st in rb_get(f"/json/stations/search?{q}") or []:
                h = urllib.parse.urlsplit(st.get("url_resolved") or st.get("url") or "").hostname or ""
                if st.get("favicon") and host and h == host:
                    fav = st["favicon"]
                    break
        ok = True
    except Exception:  # noqa: BLE001 - offline: try again later
        ok = False
    key = _norm_url(url)
    with ART_LOCK:
        _art_busy.discard(key)
        if ok:
            d = _art_load()
            d[key] = {"art": fav, "t": time.time()}
            os.makedirs(DATA_DIR, exist_ok=True)
            tmp = _art_file() + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(d, f)
            os.replace(tmp, _art_file())


def preset_art(url, label=""):
    """Cached logo for a stream link; starts a background lookup when unknown (returns "" meanwhile)."""
    if not url:
        return ""
    key = _norm_url(url)
    with ART_LOCK:
        e = _art_load().get(key)
        fresh = e and (e.get("art") or time.time() - e.get("t", 0) < ART_RETRY_S)
        if fresh:
            return e.get("art", "")
        if key in _art_busy:
            return (e or {}).get("art", "")
        _art_busy.add(key)
    threading.Thread(target=_art_lookup, args=(url, label), daemon=True).start()
    return (e or {}).get("art", "")


def _norm_url(u):
    u = (u or "").strip().rstrip("/")
    return u.split("://", 1)[1].lower() if "://" in u else u.lower()


def match_preset(np):
    """Which preset is playing: the bridge plays the preset's link over UPnP, so the speaker
    reports that link as the ContentItem location. Fills preset/presetLabel in np."""
    loc = _norm_url(np.get("location"))
    np["preset"] = 0
    if not loc:
        return
    try:
        _, text = find_config()
    except Exception:  # noqa: BLE001
        return
    labels = load_labels()
    for n, slot in slots_from(text).items():
        if slot["url"] and _norm_url(slot["url"]) == loc:
            np["preset"] = n
            np["presetLabel"] = labels.get(n, "")
            # The speaker only says "Internet Radio" for bridge playback: show the preset's name.
            if np.get("station") in ("", "Internet Radio") and np["presetLabel"]:
                np["station"] = np["presetLabel"]
            if np.get("track") == "Internet Radio":
                np["track"] = ""
            if not np.get("art"):
                np["art"] = preset_art(slot["url"], np["presetLabel"])
            return


def speaker_state():
    host = bose_host()
    out = {"host": host or "", "reachable": False}
    if not host:
        out["error"] = "BOSE_HOST isn't set in the bridge config"
        return out
    try:
        out.update(speaker_info(host))
    except SpeakerError as e:
        out["error"] = str(e)
        return out
    out["reachable"] = True
    try:
        out["nowPlaying"] = now_playing(host)
        match_preset(out["nowPlaying"])
    except SpeakerError:
        out["nowPlaying"] = None
    try:
        v = sp_get("/volume", host)
        out["volume"] = int(_t(v, "actualvolume", "0") or 0)
        out["mute"] = _t(v, "muteenabled") == "true"
    except (SpeakerError, ValueError):
        pass
    try:
        caps = sp_get("/bassCapabilities", host)
        if _t(caps, "bassAvailable") == "true":
            b = sp_get("/bass", host)
            out["bass"] = {"value": int(_t(b, "actualbass", "0") or 0),
                           "min": int(_t(caps, "bassMin", "-9") or -9), "max": int(_t(caps, "bassMax", "0") or 0)}
    except (SpeakerError, ValueError):
        pass
    try:
        srcs = sp_get("/sources", host)
        out["sources"] = [{"source": s.get("source", ""), "account": s.get("sourceAccount", ""),
                           "status": s.get("status", ""), "label": (s.text or "").strip()}
                          for s in srcs.findall("sourceItem")
                          if s.get("source") in ("AUX", "BLUETOOTH")]
    except SpeakerError:
        out["sources"] = []
    out.update(speaker_network(host))
    return out


KEYS = {"POWER", "PLAY_PAUSE", "PLAY", "PAUSE", "STOP", "NEXT_TRACK", "PREV_TRACK", "MUTE",
        "VOLUME_UP", "VOLUME_DOWN", "AUX_INPUT", "SHUFFLE_ON", "SHUFFLE_OFF",
        "PRESET_1", "PRESET_2", "PRESET_3", "PRESET_4", "PRESET_5", "PRESET_6"}


def press_key(key):
    key = str(key).upper()
    if key not in KEYS:
        raise ValueError(f"Unknown key {key}")
    for state in ("press", "release"):
        sp_post("/key", f'<key state="{state}" sender="Gabbo">{key}</key>')


def set_volume(value):
    v = max(0, min(100, int(value)))
    sp_post("/volume", f"<volume>{v}</volume>")


def set_bass(value):
    sp_post("/bass", f"<bass>{int(value)}</bass>")


def select_source(source):
    source = str(source).upper()
    if source == "AUX":
        xml = '<ContentItem source="AUX" sourceAccount="AUX"></ContentItem>'
    elif source == "BLUETOOTH":
        xml = '<ContentItem source="BLUETOOTH"></ContentItem>'
    else:
        raise ValueError("Source must be AUX or BLUETOOTH")
    sp_post("/select", xml)


def set_name(name):
    name = str(name).strip()
    if not name or len(name) > 40:
        raise ValueError("The name must be 1-40 characters")
    sp_post("/name", f"<name>{escape(name)}</name>")


def valid_ip(host):
    try:
        return isinstance(ipaddress.ip_address(host), ipaddress.IPv4Address)
    except ValueError:
        return False


def change_host(host, force=False):
    host = str(host).strip()
    if not valid_ip(host):
        raise ValueError("Enter an IPv4 address like 192.168.1.28")
    found = None
    try:
        found = speaker_info(host)
    except SpeakerError as e:
        if not force:
            raise SpeakerError(f"No SoundTouch answers at {host}: {e}") from e
    res = set_bose_host(host)
    res["speaker"] = found
    return res


def local_subnet():
    host = bose_host()
    if host and valid_ip(host):
        return ".".join(host.split(".")[:3])
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.168.1.1", 9))
        return ".".join(s.getsockname()[0].split(".")[:3])
    except OSError:
        return "192.168.1"
    finally:
        s.close()


def discover():
    subnet = local_subnet()

    def probe_ip(i):
        ip = f"{subnet}.{i}"
        try:
            info = speaker_info(ip)
            return info if info.get("deviceId") else None
        except SpeakerError:
            return None

    with ThreadPoolExecutor(max_workers=64) as ex:
        found = [r for r in ex.map(probe_ip, range(1, 255)) if r]
    current = bose_host()
    for f in found:
        f["current"] = f["ip"] == current
    return {"subnet": f"{subnet}.0/24", "speakers": found, "current": current}


# ---------------------------------------------------------------- web server
class Handler(BaseHTTPRequestHandler):
    server_version = "SoundTouchRemote"

    def log_message(self, fmt, *args):
        print(f"{self.address_string()} {fmt % args}", flush=True)

    def send_json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def body_json(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > 65536:
            raise ValueError("Request too large")
        data = json.loads(self.rfile.read(n) or b"{}")
        if not isinstance(data, dict):
            raise ValueError("Expected a JSON object")
        return data

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        try:
            if u.path in ("/", "/api/info"):
                self.send_json({"app": "soundtouch-remote", "version": VERSION, "bridge": bridge_status(),
                                "bridgeDir": BRIDGE_DIR, "host": bose_host() or ""})
            elif u.path == "/api/presets":
                self.send_json(get_state())
            elif u.path == "/api/speaker":
                self.send_json(speaker_state())
            elif u.path == "/api/discover":
                self.send_json(discover())
            elif u.path == "/api/search":
                q = urllib.parse.parse_qs(u.query).get("q", [""])[0].strip()[:80]
                self.send_json({"results": search(q) if q else []})
            else:
                self.send_json({"error": "Not found"}, 404)
        except Exception as e:  # noqa: BLE001
            self.send_json({"error": describe_error(e)}, 500)

    def do_POST(self):
        # JSON only: a browser can't send this cross-site without a CORS preflight,
        # which this server never approves, so web pages can't change anything.
        if not (self.headers.get("Content-Type") or "").startswith("application/json"):
            self.send_json({"error": "Send JSON (Content-Type: application/json)"}, 415)
            return
        try:
            data = self.body_json()
            p = self.path
            if p == "/api/check":
                self.send_json(probe(data.get("url", "")))
            elif p == "/api/presets":
                self.send_json(save(data.get("slots", [])))
            elif p == "/api/speaker/key":
                press_key(data.get("key", ""))
                self.send_json({"ok": True})
            elif p == "/api/speaker/volume":
                set_volume(data.get("value", 0))
                self.send_json({"ok": True})
            elif p == "/api/speaker/bass":
                set_bass(data.get("value", 0))
                self.send_json({"ok": True})
            elif p == "/api/speaker/source":
                select_source(data.get("source", ""))
                self.send_json({"ok": True})
            elif p == "/api/speaker/name":
                set_name(data.get("name", ""))
                self.send_json({"ok": True})
            elif p == "/api/speaker/host":
                self.send_json(change_host(data.get("host", ""), bool(data.get("force"))))
            else:
                self.send_json({"error": "Not found"}, 404)
        except (ValueError, SpeakerError, LinkError) as e:
            self.send_json({"error": str(e)}, 400)
        except Exception as e:  # noqa: BLE001
            self.send_json({"error": describe_error(e)}, 500)


def main():
    srv = ThreadingHTTPServer(("", PORT), Handler)
    srv.daemon_threads = True
    print(f"SoundTouch Remote {VERSION} on :{PORT}, bridge dir {BRIDGE_DIR}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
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
