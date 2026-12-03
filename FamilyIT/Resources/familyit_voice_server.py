# /// script
# requires-python = ">=3.10,<3.14"
# dependencies = [
#   "kokoro-onnx>=0.4.9",
#   "soundfile>=0.12",
# ]
# ///
"""Family IT local neural voice.

Runs the Kokoro-82M text-to-speech model entirely on this Mac and serves WAV
audio on 127.0.0.1 only. Family IT launches it with `uv run --script`, so the
Python dependencies are cached by uv and nothing is installed globally.

    GET  /health                  -> {"ready": true, "voices": [...]}
    POST /speak {"text","voice","speed"} -> audio/wav (24 kHz mono)

No text or audio is written to disk or sent over the network. Model files are
downloaded once (by Family IT) into the model directory passed on the command line.
"""

from __future__ import annotations

import argparse
import io
import json
import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import soundfile as sf
from kokoro_onnx import Kokoro

MAX_TEXT = 2_000
_lock = threading.Lock()


def make_handler(kokoro: Kokoro, voices: list[str], token: str):
    class Handler(BaseHTTPRequestHandler):
        server_version = "FamilyITVoice/1"

        def log_message(self, *_args):  # keep request text out of logs
            pass

        def _authorized(self) -> bool:
            return self.headers.get("X-FamilyIT-Token", "") == token

        def _json(self, status: int, body: dict):
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if not self._authorized():
                return self._json(403, {"error": "forbidden"})
            if self.path == "/health":
                return self._json(200, {"ready": True, "voices": voices})
            self._json(404, {"error": "not found"})

        def do_POST(self):
            if not self._authorized():
                return self._json(403, {"error": "forbidden"})
            if self.path != "/speak":
                return self._json(404, {"error": "not found"})
            try:
                length = min(int(self.headers.get("Content-Length", "0")), 64_000)
                request = json.loads(self.rfile.read(length) or b"{}")
                text = str(request.get("text", "")).strip()[:MAX_TEXT]
                voice = str(request.get("voice", "af_heart"))
                speed = float(request.get("speed", 1.0))
            except (ValueError, TypeError):
                return self._json(400, {"error": "bad request"})
            if not text:
                return self._json(400, {"error": "empty text"})
            if voice not in voices:
                voice = "af_heart"
            speed = min(max(speed, 0.6), 1.5)
            try:
                with _lock:  # one ONNX session; serialize inference
                    samples, rate = kokoro.create(text, voice=voice, speed=speed, lang="en-us")
            except Exception as error:  # noqa: BLE001 - report, keep serving
                return self._json(500, {"error": type(error).__name__})
            buffer = io.BytesIO()
            sf.write(buffer, samples, rate, format="WAV", subtype="PCM_16")
            data = buffer.getvalue()
            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--voices", required=True)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    token = sys.stdin.readline().strip()  # shared secret from the app, never on argv

    kokoro = Kokoro(args.model, args.voices)
    voices = sorted(kokoro.get_voices())
    # Warm the graph so the first real sentence is fast.
    kokoro.create("Ready.", voice="af_heart", speed=1.0, lang="en-us")

    server = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(kokoro, voices, token))
    # The app reads this single line to learn the port.
    print(json.dumps({"port": server.server_address[1]}), flush=True)

    def exit_when_app_quits():
        # Family IT keeps stdin open; EOF means the app exited or crashed.
        while sys.stdin.readline():
            pass
        os._exit(0)

    threading.Thread(target=exit_when_app_quits, daemon=True).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
