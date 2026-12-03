#!/usr/bin/env python3
"""グラスの代わりになる模擬サーバー。実機の検証ではなく、Mac側の受信処理を確認するためのもの。

使い方: python3 tools/mock_glasses.py 画像.jpg [画像2.jpg ...] [--audio 16k-mono.wav]
アプリの設定で、接続先を 127.0.0.1、ポートを 映像8181・音声8182・状態同期8180 にする。
標準入力に single / double / long を入力するとボタン操作になる。
"""
import argparse, json, math, struct, sys, threading, time, wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

p = argparse.ArgumentParser()
p.add_argument("images", nargs="+")
p.add_argument("--audio")
p.add_argument("--video-port", type=int, default=8181)
p.add_argument("--control-port", type=int, default=8180)
p.add_argument("--audio-port", type=int, default=8182)
p.add_argument("--fps", type=float, default=15)
p.add_argument("--bind", default="127.0.0.1")
a = p.parse_args()
frames = [open(f, "rb").read() for f in a.images]
pcm = None
if a.audio:
    w = wave.open(a.audio)
    assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (16000, 1, 2), "16kHz/モノラル/16bitのWAVが必要です"
    pcm = w.readframes(w.getnframes())
state = {"button_seq": 0, "button": "single", "rssi": -50}
lamp = None

class H(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        global lamp
        try:
            if self.path == "/stream":
                print("映像 接続", flush=True)
                self.send_response(200)
                self.send_header("Content-Type", "multipart/x-mixed-replace;boundary=frame")
                self.end_headers()
                i = 0
                while True:
                    f = frames[int(i / a.fps / 2) % len(frames)]
                    self.wfile.write(b"\r\n--frame\r\nContent-Type: image/jpeg\r\nContent-Length: %d\r\n\r\n" % len(f) + f)
                    i += 1
                    time.sleep(1 / a.fps)
            elif self.path == "/audio":
                print("音声 接続", flush=True)
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.end_headers()
                start, n = time.time(), 0
                while True:
                    if pcm: chunk = (pcm * 2)[n * 2 % len(pcm):][:1280]
                    else: chunk = struct.pack("<640h", *(int(6000 * math.sin(2 * math.pi * 440 * (n + k) / 16000)) for k in range(640)))
                    self.wfile.write(chunk)
                    n += 640
                    time.sleep(max(0, start + n / 16000 - time.time()))
            elif self.path.startswith("/sync"):
                rec = self.path.endswith("rec=1")
                if rec != lamp:
                    lamp = rec
                    print("ランプ", "点灯" if rec else "消灯", flush=True)
                body = json.dumps(state).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else: self.send_error(404)
        except (BrokenPipeError, ConnectionResetError): print("切断", self.path, flush=True)

for port in [a.video_port, a.control_port, a.audio_port]:
    threading.Thread(target=ThreadingHTTPServer((a.bind, port), H).serve_forever, daemon=True).start()
print("開始", flush=True)
for line in sys.stdin:
    if line.strip() in ("single", "double", "long"):
        state["button"] = line.strip()
        state["button_seq"] += 1
while True: time.sleep(1)
