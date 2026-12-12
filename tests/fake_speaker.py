"""Fake Bose SoundTouch (Web API on :8090 subset) + fake audio stream, for tests."""
import sys, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

STATE = {"volume": 25, "bass": 0, "source": "LOCAL_INTERNET_RADIO", "name": "SoundTouch 10 andrei", "posts": [], "location": ""}

def xml_for(path):
    s = STATE
    if path == "/info":
        return f'''<info deviceID="EC1127AE3220"><name>{s["name"]}</name><type>SoundTouch 10</type>
<components><component><componentCategory>SCM</componentCategory><softwareVersion>27.0.6.46330.5043500 epdbuild.trunk</softwareVersion><serialNumber>X</serialNumber></component></components>
<networkInfo type="SCM"><macAddress>EC1127AE3220</macAddress><ipAddress>{HOST}</ipAddress></networkInfo></info>'''
    if path == "/now_playing":
        if s["source"] == "UPNP":
            return f'''<nowPlaying deviceID="EC1127AE3220" source="UPNP" sourceAccount="UPnPUserName"><ContentItem source="UPNP" location="{s["location"]}" sourceAccount="UPnPUserName" isPresetable="false"><itemName>Internet Radio</itemName></ContentItem>
<track>Internet Radio</track><artist/><album/><stationName/><art artImageStatus="SHOW_DEFAULT_IMAGE"/><playStatus>PLAY_STATE</playStatus></nowPlaying>'''
        if s["source"] == "STANDBY":
            return '<nowPlaying deviceID="EC1127AE3220" source="STANDBY"><ContentItem source="STANDBY" isPresetable="false" /></nowPlaying>'
        return f'''<nowPlaying deviceID="EC1127AE3220" source="{s["source"]}"><ContentItem source="{s["source"]}" isPresetable="true"><itemName>Radio Hot</itemName></ContentItem>
<track>Song A</track><artist>Artist B</artist><album></album><stationName>Radio Hot Style</stationName><art artImageStatus="IMAGE_PRESENT">http://x/art.png</art><playStatus>PLAY_STATE</playStatus></nowPlaying>'''
    if path == "/volume":
        return f'<volume deviceID="EC1127AE3220"><targetvolume>{s["volume"]}</targetvolume><actualvolume>{s["volume"]}</actualvolume><muteenabled>false</muteenabled></volume>'
    if path == "/bassCapabilities":
        return '<bassCapabilities deviceID="EC1127AE3220"><bassAvailable>true</bassAvailable><bassMin>-9</bassMin><bassMax>0</bassMax><bassDefault>0</bassDefault></bassCapabilities>'
    if path == "/bass":
        return f'<bass deviceID="EC1127AE3220"><targetbass>{s["bass"]}</targetbass><actualbass>{s["bass"]}</actualbass></bass>'
    if path == "/sources":
        return '<sources deviceID="EC1127AE3220"><sourceItem source="AUX" sourceAccount="AUX" status="READY" isLocal="true">AUX IN</sourceItem><sourceItem source="BLUETOOTH" status="UNAVAILABLE" isLocal="true" /><sourceItem source="TUNEIN" status="READY" isLocal="false" /></sources>'
    if path == "/networkInfo":
        return f'<networkInfo wifiProfileCount="1"><interfaces><interface type="WIFI_INTERFACE" name="wlan0" macAddress="EC1127AE3220" ipAddress="{HOST}" ssid="TIM-Home" frequencyKHz="2437000" state="NETWORK_WIFI_CONNECTED" signal="GOOD_SIGNAL" mode="STATION" /></interfaces></networkInfo>'
    return None

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == "/stream.mp3":
            self.send_response(200); self.send_header("Content-Type", "audio/mpeg"); self.end_headers()
            self.wfile.write(b"\xff\xfb" * 4096); return
        if self.path.startswith("/json/stations/byurl"):
            import json, urllib.parse
            url = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query).get("url", [""])[0]
            res = [{"name": "Radio Hot Style", "favicon": f"http://{HOST}:{PORT}/logo.png"}] if "radiohot" in url else []
            b = json.dumps(res).encode(); self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(b); return
        if self.path.startswith("/json/stations/search"):
            import json
            b = b"[]"; self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(b); return
        if self.path == "/page":
            self.send_response(200); self.send_header("Content-Type", "text/html"); self.end_headers()
            self.wfile.write(b"<html>hi</html>"); return
        x = xml_for(self.path)
        if x is None:
            self.send_response(404); self.end_headers(); return
        b = x.encode(); self.send_response(200); self.send_header("Content-Type", "text/xml"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0); body = self.rfile.read(n).decode()
        STATE["posts"].append((self.path, body))
        import re
        if self.path == "/volume": STATE["volume"] = int(re.search(r">(-?\d+)<", body).group(1))
        if self.path == "/bass": STATE["bass"] = int(re.search(r">(-?\d+)<", body).group(1))
        if self.path == "/name": STATE["name"] = re.search(r"<name>(.*)</name>", body).group(1)
        if self.path == "/select":
            STATE["source"] = re.search(r'source="(\w+)"', body).group(1)
            m = re.search(r'location="([^"]*)"', body); STATE["location"] = m.group(1) if m else ""
        resp = b'<?xml version="1.0" encoding="UTF-8" ?><status>/' + self.path.strip("/").encode() + b'</status>'
        self.send_response(200); self.send_header("Content-Length", str(len(resp))); self.end_headers(); self.wfile.write(resp)
    def do_PUT(self): self.do_POST()

HOST = sys.argv[1]; PORT = int(sys.argv[2])
if __name__ == "__main__":
    srv = ThreadingHTTPServer((HOST, PORT), H)
    open(sys.argv[3], "w").write("ready")
    srv.serve_forever()
