"""Chạy app trên iPhone giả lập với bản ghi ghép dài, kiểm tra không mất câu nào."""
import array, json, os, subprocess, sys, time, wave

app, wavs, n = sys.argv[1], sys.argv[2], 12
want = ["hỗ trợ cho lâu lâu cũng cho gạo cho này kia", "những nơi đã khống chế được căn bệnh", "âm lượng tivi giảm"]
pcm = array.array("h"); rate = 0
for m in range(n * 3):
    for k in range(3):
        w = wave.open(f"{wavs}/{k}.wav")
        assert w.getsampwidth() == 2 and w.getnchannels() == 1
        rate = w.getframerate()
        pcm.frombytes(w.readframes(w.getnframes())); pcm.extend([0] * int(rate * [.3, .8, 1.5][m % 3]))
src = "/tmp/selftest.wav"
o = wave.open(src, "wb"); o.setnchannels(1); o.setsampwidth(2); o.setframerate(rate); o.writeframes(pcm.tobytes()); o.close()
if os.path.exists(src + ".json"): os.remove(src + ".json")

# Máy chủ giả đóng vai Gemini: model đầu luôn báo hết lượt, model sau trả lời theo đúng khuôn.
import base64, re, threading
from http.server import BaseHTTPRequestHandler, HTTPServer
log = []
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        q = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        parts = q["contents"][0]["parts"]; text = parts[-1]["text"]
        assert self.headers["x-goog-api-key"] == "thu"
        if "gemini-3.8-flash" in self.path: return self.out(429, {"error": {"code": 429, "message": "quota", "status": "RESOURCE_EXHAUSTED"}})
        if "inline_data" in parts[0]:
            a = base64.b64decode(parts[0]["inline_data"]["data"]); log.append(len(a))
            assert a[4:8] == b"ftyp"
            ans = json.dumps([{"t": "00:02", "text": "câu một"}, {"t": "01:30", "text": "câu hai"}])
        elif "responseSchema" in q.get("generationConfig", {}):
            ans = json.dumps([{"i": x["i"], "text": x["text"] + "!"} for x in json.loads(text[text.rindex("\n\n") + 2:])])
        else: ans = "## Ý chính\n- xong"
        self.out(200, {"candidates": [{"content": {"parts": [{"text": "nghĩ", "thought": True}, {"text": ans}]}, "finishReason": "STOP"}]})
    def out(self, c, o):
        b = json.dumps(o).encode(); self.send_response(c); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
srv = HTTPServer(("127.0.0.1", 8765), H); threading.Thread(target=srv.serve_forever, daemon=True).start()

def sh(*a, **k): return subprocess.run(a, check=True, text=True, capture_output=True, **k).stdout
devs = json.loads(sh("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
phones = [d for r in sorted(devs, reverse=True) if "iOS" in r for d in devs[r] if d["name"].startswith("iPhone")]
print("may gia lap:", phones[0]["name"]); u = phones[0]["udid"]
sh("xcrun", "simctl", "bootstatus", u, "-b")
sh("xcrun", "simctl", "install", u, app)
sh("xcrun", "simctl", "launch", u, "com.minhhoang.ghibai", env={**os.environ, "SIMCTL_CHILD_GHIBAI_SELFTEST": src})
for _ in range(120):
    if os.path.exists(src + ".json"): break
    time.sleep(2)
time.sleep(1)
r = json.load(open(src + ".json"))
if "error" in r: sys.exit("LOI: " + r["error"])
print(r["engine"], "| am thanh %.0fs, chay %.1fs" % (r["audio"], r["took"]))
for s in r["segments"][:8]: print("  [%.1f-%.1f] %s" % (s["s"], s["e"], s["t"]))
text = " ".join(" ".join(s["t"] for s in r["segments"]).lower().replace(".", " ").split()).replace("ti vi", "tivi")
for w in want: print(text.count(w), "/", n * 3, w)
assert "tiếng Việt" in r["engine"]
assert all(text.count(w) >= n * 3 - 1 for w in want), "mất câu"
assert all(a["s"] <= b["s"] for a, b in zip(r["segments"], r["segments"][1:])), "mốc giờ sai thứ tự"
print("gemini gia: khuc", log, "moc gio", r["heard"], r["sum"], "keychain", r["key"])
assert len(log) == 2 and len(r["heard"]) == 4 and max(log) < 4_000_000
assert r["heard"][0][0] == 2 and 290 < r["heard"][2][0] < 303 and abs(r["heard"][3][1] - r["audio"]) < 1
assert r["fixed"] == [s["t"] + "!" for s in r["segments"]] and r["sum"].endswith("xong")
print("DAT")
