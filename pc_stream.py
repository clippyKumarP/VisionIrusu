#!/usr/bin/env python3
"""
VisionIrusu PC MJPEG Streamer (Windows)
Captures a desktop monitor with mss, encodes JPEG frames with OpenCV,
and serves a low-latency MJPEG stream via Flask.

Install:
    pip install mss opencv-python flask

Run:
    python pc_stream.py --width 1280 --fps 30 --quality 75
"""

import argparse
import socket
import threading
import time
from typing import Optional

import cv2
import mss
import numpy as np
from flask import Flask, Response, jsonify

app = Flask(__name__)


class ScreenCaptureBuffer:
    """Thread-safe background screen capture producing latest JPEG bytes."""

    def __init__(self, monitor_index: int, target_fps: int, max_width: int, jpeg_quality: int):
        self.monitor_index = monitor_index
        self.target_fps = max(1, target_fps)
        self.max_width = max(0, max_width)
        self.jpeg_quality = int(np.clip(jpeg_quality, 10, 100))

        self._lock = threading.Lock()
        self._cond = threading.Condition(self._lock)
        self._latest_jpeg: Optional[bytes] = None
        self._frame_id: int = 0
        self._running = False
        self._thread: Optional[threading.Thread] = None
        self._capture_size = (0, 0)

    def start(self) -> None:
        if self._running:
            return
        self._running = True
        self._thread = threading.Thread(target=self._capture_loop, daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._running = False
        with self._cond:
            self._cond.notify_all()
        if self._thread is not None:
            self._thread.join(timeout=2.0)

    def wait_for_frame(self, last_frame_id: int, timeout: float = 2.0) -> tuple[int, Optional[bytes]]:
        with self._cond:
            if self._frame_id == last_frame_id and self._running:
                self._cond.wait(timeout=timeout)
            return self._frame_id, self._latest_jpeg

    @property
    def status(self) -> dict:
        with self._lock:
            return {
                "frame_id": self._frame_id,
                "resolution": f"{self._capture_size[0]}x{self._capture_size[1]}",
                "target_fps": self.target_fps,
                "jpeg_quality": self.jpeg_quality,
            }

    def _capture_loop(self) -> None:
        frame_interval = 1.0 / float(self.target_fps)
        encode_params = [int(cv2.IMWRITE_JPEG_QUALITY), self.jpeg_quality]

        # Create mss instance inside the capture thread (Windows GDI handles are thread-local)
        with mss.mss() as sct:
            if self.monitor_index < 0 or self.monitor_index >= len(sct.monitors):
                monitor_idx = 1 if len(sct.monitors) > 1 else 0
                print(
                    f"[warn] Monitor index {self.monitor_index} out of range "
                    f"(0..{len(sct.monitors) - 1}); falling back to {monitor_idx}."
                )
            else:
                monitor_idx = self.monitor_index

            monitor = sct.monitors[monitor_idx]
            print(
                f"[info] Capturing monitor {monitor_idx}: "
                f"{monitor['width']}x{monitor['height']} at ({monitor['left']}, {monitor['top']})"
            )

            while self._running:
                t_start = time.perf_counter()

                raw = sct.grab(monitor)
                # mss returns BGRA uint8 buffer; slice off alpha channel for fast JPEG encoding
                frame = np.asarray(raw)[:, :, :3]

                h, w = frame.shape[:2]
                if self.max_width > 0 and w > self.max_width:
                    scale = self.max_width / float(w)
                    new_w = self.max_width
                    new_h = max(1, int(round(h * scale)))
                    frame = cv2.resize(frame, (new_w, new_h), interpolation=cv2.INTER_AREA)
                    h, w = new_h, new_w

                ok, encoded = cv2.imencode(".jpg", frame, encode_params)
                if ok:
                    jpeg_bytes = encoded.tobytes()
                    with self._cond:
                        self._latest_jpeg = jpeg_bytes
                        self._frame_id += 1
                        self._capture_size = (w, h)
                        self._cond.notify_all()

                elapsed = time.perf_counter() - t_start
                sleep_time = frame_interval - elapsed
                if sleep_time > 0:
                    time.sleep(sleep_time)


capture_buffer: Optional[ScreenCaptureBuffer] = None


def get_lan_ip() -> str:
    """Best-effort detection of this PC's local network IPv4 address."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        return sock.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        sock.close()


def generate_mjpeg():
    assert capture_buffer is not None
    last_id = -1
    while True:
        frame_id, jpeg = capture_buffer.wait_for_frame(last_id, timeout=2.0)
        if jpeg is None or frame_id == last_id:
            continue
        last_id = frame_id
        yield (
            b"--frame\r\n"
            b"Content-Type: image/jpeg\r\n"
            b"Content-Length: " + str(len(jpeg)).encode("ascii") + b"\r\n\r\n"
            + jpeg
            + b"\r\n"
        )


@app.route("/")
def index():
    ip = get_lan_ip()
    port = app.config.get("STREAM_PORT", 5000)
    stream_url = f"http://{ip}:{port}/stream"
    return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>VisionIrusu Stream</title>
  <style>
    body {{ background: #0c0d10; color: #f2f4f8; font-family: system-ui, sans-serif; margin: 24px; text-align: center; }}
    code {{ background: #1c1f26; padding: 6px 10px; border-radius: 8px; user-select: all; }}
    img {{ max-width: 90vw; max-height: 75vh; margin-top: 16px; border-radius: 12px; border: 1px solid #2b303a; }}
  </style>
</head>
<body>
  <h2>VisionIrusu PC Stream</h2>
  <p>Enter this URL in VisionIrusu on your iPhone: <code>{stream_url}</code></p>
  <img src="/stream" alt="Live MJPEG stream">
</body>
</html>"""


@app.route("/stream")
@app.route("/video_feed")
def stream():
    return Response(
        generate_mjpeg(),
        mimetype="multipart/x-mixed-replace; boundary=frame",
        headers={
            "Cache-Control": "no-cache, no-store, must-revalidate",
            "Pragma": "no-cache",
            "Expires": "0",
        },
    )


@app.route("/health")
def health():
    assert capture_buffer is not None
    return jsonify({"status": "ok", **capture_buffer.status})


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="VisionIrusu Windows PC MJPEG streamer")
    parser.add_argument("--host", default="0.0.0.0", help="Bind address (default: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=5000, help="HTTP port (default: 5000)")
    parser.add_argument(
        "--monitor",
        type=int,
        default=1,
        help="Monitor index for mss (1 = primary, 2 = secondary, 0 = all combined)",
    )
    parser.add_argument("--fps", type=int, default=30, help="Target capture FPS (default: 30)")
    parser.add_argument(
        "--width",
        type=int,
        default=1280,
        help="Max output width in pixels, 0 = native (default: 1280)",
    )
    parser.add_argument(
        "--quality",
        type=int,
        default=75,
        help="JPEG quality 10-100 (default: 75)",
    )
    return parser.parse_args()


def main() -> None:
    global capture_buffer
    args = parse_args()

    lan_ip = get_lan_ip()
    app.config["STREAM_PORT"] = args.port

    capture_buffer = ScreenCaptureBuffer(
        monitor_index=args.monitor,
        target_fps=args.fps,
        max_width=args.width,
        jpeg_quality=args.quality,
    )
    capture_buffer.start()

    print("=" * 56)
    print(" VisionIrusu PC MJPEG Streamer")
    print(f" Stream URL : http://{lan_ip}:{args.port}/stream")
    print(f" Web Preview: http://{lan_ip}:{args.port}/")
    print(f" Settings   : monitor={args.monitor}, fps={args.fps}, width={args.width}, quality={args.quality}")
    print("=" * 56)
    print("Tip: Allow Python / TCP port", args.port, "through Windows Defender Firewall (Private network).")

    try:
        app.run(host=args.host, port=args.port, threaded=True, debug=False, use_reloader=False)
    except KeyboardInterrupt:
        pass
    finally:
        capture_buffer.stop()
        print("\n[info] Streamer stopped.")


if __name__ == "__main__":
    main()
