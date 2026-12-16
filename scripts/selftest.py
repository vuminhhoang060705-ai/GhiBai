"""Chạy app trên iPhone giả lập với bản ghi ghép dài, kiểm tra không mất câu nào."""
import array, json, os, subprocess, sys, time, wave

app, wavs, n = sys.argv[1], sys.argv[2], 12
want = ["hỗ trợ cho lâu lâu cũng cho gạo cho này kia", "những nơi đã khống chế được căn bệnh", "âm lượng tivi giảm"]
pcm = array.array("h"); rate = 0
for m in range(n):
    for k in range(3):
        w = wave.open(f"{wavs}/{k}.wav")
        assert w.getsampwidth() == 2 and w.getnchannels() == 1
        rate = w.getframerate()
        pcm.frombytes(w.readframes(w.getnframes())); pcm.extend([0] * int(rate * [.3, .8, 1.5][m % 3]))
src = "/tmp/selftest.wav"
o = wave.open(src, "wb"); o.setnchannels(1); o.setsampwidth(2); o.setframerate(rate); o.writeframes(pcm.tobytes()); o.close()
if os.path.exists(src + ".json"): os.remove(src + ".json")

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
for w in want: print(text.count(w), "/", n, w)
assert "tiếng Việt" in r["engine"]
assert all(text.count(w) == n for w in want), "mất câu"
assert all(a["s"] <= b["s"] for a, b in zip(r["segments"], r["segments"][1:])), "mốc giờ sai thứ tự"
print("DAT")
