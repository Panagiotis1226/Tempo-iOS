#!/usr/bin/env python3
"""A small Xtream Codes panel for trying the app and for the UI tests.

    python3 Tools/mock_panel.py [--port 8080] [--channels 60] [--movies 40] [--series 12]

Sign in to http://127.0.0.1:8080 as demo / demo. Plain http on purpose: that is what most
providers serve. Uses only the standard library and the two clips in Tools/fixtures.

Quirks it copies from real panels, so the app's handling of them stays covered:
  - channels whose number ends in 3 only play as HLS; MPEG-TS answers 404
  - one channel in seven has no guide
  - channel 1 keeps a catch-up archive
  - numbers arrive as text in some fields and as numbers in others
"""
import argparse
import base64
import json
import os
import re
import struct
import sys
import threading
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qsl, urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
CLIP_TS = os.path.join(HERE, "fixtures", "clip.ts")
CLIP_MKV = os.path.join(HERE, "fixtures", "clip.mkv")
CLIP_TS_SECONDS = 20.0
CLIP_MKV_SECONDS = 60.0

GROUPS = ["News", "Sports", "Entertainment", "Kids", "Music", "Documentary"]
TITLES = ["The Long Harbour", "Paper Lanterns", "North of Midnight", "Glass Orchard", "Second Winter",
          "The Quiet Mile", "Saltwater", "Low Orbit", "Copper Hill", "A Field in June", "Night Ferry",
          "The Cartographer", "Slow Thunder", "Open Water", "The Last Reel", "Amber Road"]
GENRES = ["Drama", "Action", "Comedy", "Family"]
PROGRAMMES = ["Evening News", "Weather and Travel", "The Quiz Hour", "Wild Coasts", "Football Tonight",
              "Late Film: The Long Road Home", "Night Music", "World Report", "Early Edition", "Breakfast"]

args = None
requests_seen = []
lock = threading.Lock()


def png(width, height, rgb):
    """A flat-colour PNG with a lighter band, so posters and logos are not blank."""
    r, g, b = rgb
    light = bytes((min(255, r + 60), min(255, g + 60), min(255, b + 60)))
    dark = bytes((r, g, b))
    rows = b""
    for y in range(height):
        band = height // 3 <= y < height // 3 + max(height // 6, 2)
        rows += b"\x00" + (light if band else dark) * width

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows, 6)) + chunk(b"IEND", b"")


def colour(n):
    palette = [(52, 86, 140), (140, 60, 70), (40, 110, 90), (120, 90, 40), (90, 60, 130), (40, 100, 130), (130, 70, 110)]
    return palette[n % len(palette)]


def b64(text):
    return base64.b64encode(text.encode()).decode()


def channel_name(i):
    group = GROUPS[(i - 1) % len(GROUPS)]
    n = (i - 1) // len(GROUPS) + 1
    return f"{group} {n}" + (" HD" if n % 3 == 0 else "")


def movie_name(i):
    return TITLES[(i - 1) % len(TITLES)] + ("" if i <= len(TITLES) else f" {(i - 1) // len(TITLES) + 1}")


def series_name(i):
    return TITLES[(i * 3) % len(TITLES)] + ": The Series"


def live_streams(base):
    return [{
        "num": i, "name": channel_name(i), "stream_type": "live", "stream_id": 1000 + i,
        "stream_icon": f"{base}/img/l{i}.png" if i % 4 else "", "epg_channel_id": f"ch{i}",
        "added": str(1700000000 + i), "category_id": str((i - 1) % len(GROUPS) + 1), "custom_sid": "",
        "tv_archive": 1 if i == 1 else 0, "direct_source": "", "tv_archive_duration": 2 if i == 1 else 0,
        "category_ids": [(i - 1) % len(GROUPS) + 1],
    } for i in range(1, args.channels + 1)]


def vod_streams(base):
    return [{
        "num": i, "name": movie_name(i), "stream_type": "movie", "stream_id": 500 + i,
        "stream_icon": f"{base}/img/p{i}.png" if i % 5 else "", "rating": str(5 + (i * 7) % 40 / 10),
        "rating_5based": 3.5, "added": str(1700000000 + i * 1000), "category_id": str(10 + i % len(GENRES)),
        "container_extension": "mkv", "custom_sid": "", "direct_source": "",
    } for i in range(1, args.movies + 1)]


def series_list(base):
    return [{
        "num": i, "name": series_name(i), "series_id": 899 + i, "cover": f"{base}/img/p{100 + i}.png",
        "plot": "A plot.", "cast": "A, B", "director": "C", "genre": "Drama", "releaseDate": "2020",
        "last_modified": str(1700000000 + i), "rating": "8", "backdrop_path": [], "youtube_trailer": "",
        "category_id": "20",
    } for i in range(1, args.series + 1)]


def series_info(series_id):
    def episode(season, n):
        return {"id": str(series_id * 10 + season * 3 + n), "episode_num": n, "title": f"Episode {n}",
                "container_extension": "mkv", "season": season,
                "info": {"plot": f"What happens in episode {n}.", "duration": "00:01:00", "movie_image": ""}}
    return {"seasons": [],
            "info": {"name": series_name(series_id - 899), "plot": "Two seasons about a small town and a long winter.",
                     "genre": "Drama", "cast": "A. Actor, B. Actor", "cover": ""},
            "episodes": {"1": [episode(1, 2), episode(1, 1), episode(1, 3)], "2": [episode(2, 1), episode(2, 2)]}}


def short_epg(stream_id, limit):
    if stream_id % 7 == 3:
        return {"epg_listings": []}
    start = int(time.time()) // 1800 * 1800 - 900
    rows = []
    for i in range(10):
        length = 1800 if i % 3 else 3600
        rows.append({"id": str(i), "title": b64(PROGRAMMES[(i + stream_id) % len(PROGRAMMES)]),
                     "description": b64("What this programme is about."),
                     "start_timestamp": str(start), "stop_timestamp": str(start + length)})
        start += length
    return {"epg_listings": rows[:limit]}


def data_table(stream_id):
    start = int(time.time()) // 3600 * 3600 - 6 * 3600
    now = time.time()
    rows = []
    for i in range(14):
        end = start + 3600
        stamp = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(start))
        rows.append({"id": str(i), "title": b64(PROGRAMMES[(i + stream_id) % len(PROGRAMMES)]),
                     "description": b64("What this programme is about."),
                     "start": stamp, "end": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(end)),
                     "start_timestamp": str(start), "stop_timestamp": str(end),
                     "has_archive": 1 if end <= now and stream_id == 1001 else 0,
                     "now_playing": 1 if start <= now < end else 0})
        start = end
    return {"epg_listings": rows}


def live_playlist(number):
    """A channel as HLS: a window of three pieces that moves on with the clock and never ends.

    Every piece is the same clip, so each one starts its timestamps again and is marked as a
    break in the stream.
    """
    piece = int(CLIP_TS_SECONDS)
    newest = int(time.time()) // piece
    lines = ["#EXTM3U", "#EXT-X-VERSION:3", f"#EXT-X-TARGETDURATION:{piece}",
             f"#EXT-X-MEDIA-SEQUENCE:{newest - 2}", f"#EXT-X-DISCONTINUITY-SEQUENCE:{newest - 2}"]
    for n in range(newest - 2, newest + 1):
        lines += ["#EXT-X-DISCONTINUITY", f"#EXTINF:{piece}.0,", f"/segment/{number}.ts?n={n}"]
    return "\n".join(lines) + "\n"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *a):
        if args.verbose:
            sys.stderr.write("%s %s\n" % (time.strftime("%H:%M:%S"), fmt % a))

    def send(self, status, body=b"", kind="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def send_json(self, value):
        self.send(200, json.dumps(value).encode())

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        url = urlsplit(self.path)
        query = dict(parse_qsl(url.query))
        with lock:
            requests_seen.append(self.path)
        base = "http://" + self.headers.get("Host", f"127.0.0.1:{args.port}")
        if url.path == "/player_api.php":
            return self.api(query, base)
        if url.path == "/seen":      # for the UI tests: what the app asked for
            with lock:
                return self.send_json(requests_seen)
        image = re.match(r"^/img/([pl])(\d+)\.png$", url.path)
        if image:
            size = (200, 300) if image.group(1) == "p" else (160, 100)
            return self.send(200, png(size[0], size[1], colour(int(image.group(2)))), "image/png")
        if url.path.startswith("/timeshift/") or url.path == "/streaming/timeshift.php":
            return self.file(CLIP_MKV, "video/x-matroska", CLIP_MKV_SECONDS)
        if re.match(r"^/segment/\d+\.ts$", url.path):
            return self.file(CLIP_TS, "video/mp2t")
        stream = re.match(r"^/(live|movie|series)/([^/]+)/([^/]+)/(\d+)\.(\w+)$", url.path)
        if not stream or stream.group(2) != args.user or stream.group(3) != args.password:
            return self.send(404)
        kind, number, ext = stream.group(1), int(stream.group(4)), stream.group(5)
        if kind != "live":
            return self.file(CLIP_MKV, "video/x-matroska", CLIP_MKV_SECONDS)
        hls_only = number % 10 == 3
        if ext == "m3u8":
            return self.send(200, live_playlist(number).encode(), "application/vnd.apple.mpegurl")
        if hls_only:
            return self.send(404)
        return self.live()

    def api(self, q, base):
        if q.get("username") != args.user or q.get("password") != args.password:
            return self.send_json({"user_info": {"auth": 0}})
        action = q.get("action")
        host, _, port = base[len("http://"):].partition(":")
        if action is None:
            return self.send_json({
                "user_info": {"username": args.user, "password": args.password, "message": "", "auth": 1,
                              "status": "Active", "exp_date": "1893456000", "is_trial": "0", "active_cons": "0",
                              "created_at": "1700000000", "max_connections": "2",
                              "allowed_output_formats": ["m3u8", "ts"]},
                "server_info": {"url": host, "port": port or "80", "https_port": "443", "server_protocol": "http",
                                "rtmp_port": "1935", "timezone": "UTC", "timestamp_now": int(time.time()),
                                "time_now": time.strftime("%Y-%m-%d %H:%M:%S")}})
        if action == "get_live_categories":
            return self.send_json([{"category_id": str(n + 1), "category_name": g, "parent_id": 0} for n, g in enumerate(GROUPS)])
        if action == "get_vod_categories":
            return self.send_json([{"category_id": str(10 + n), "category_name": g, "parent_id": 0} for n, g in enumerate(GENRES)])
        if action == "get_series_categories":
            return self.send_json([{"category_id": "20", "category_name": "Drama", "parent_id": 0}])
        if action == "get_live_streams":
            return self.send_json(live_streams(base))
        if action == "get_vod_streams":
            return self.send_json(vod_streams(base))
        if action == "get_series":
            return self.send_json(series_list(base))
        if action == "get_vod_info":
            n = int(q.get("vod_id", "501"))
            return self.send_json({"info": {
                "plot": "A lighthouse keeper finds a letter that was never sent, and sets out to deliver it.",
                "genre": GENRES[n % len(GENRES)], "cast": "A. Actor, B. Actor", "director": "C. Director",
                "duration": "00:01:00", "releasedate": "2021-05-05", "rating": 7.5, "movie_image": ""},
                "movie_data": {"stream_id": n, "container_extension": "mkv"}})
        if action == "get_series_info":
            return self.send_json(series_info(int(q.get("series_id", "900"))))
        if action == "get_short_epg":
            return self.send_json(short_epg(int(q.get("stream_id", "0")), int(q.get("limit", "4"))))
        if action == "get_simple_data_table":
            return self.send_json(data_table(int(q.get("stream_id", "0"))))
        return self.send_json([])

    def file(self, path, kind, seconds=0.0):
        """A file, or the part of it asked for.

        With `seconds`, how long the file plays, it is sent only a little faster than it
        plays after a first burst, as a real server sends a film. A player then never has
        the whole thing, and moving forward in it means asking for another part.
        """
        size = os.path.getsize(path)
        start, end = 0, size - 1
        ranged = self.headers.get("Range", "")
        if ranged.startswith("bytes="):
            first, _, last = ranged[6:].partition("-")
            start = int(first or 0)
            end = min(int(last), size - 1) if last else size - 1
        self.send_response(206 if ranged else 200)
        self.send_header("Content-Type", kind)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(max(end - start + 1, 0)))
        if ranged:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if self.command == "HEAD":
            return
        left = end - start + 1
        asked = left
        rate = size / seconds * args.movie_speed if seconds and args.movie_speed > 0 else 0
        burst = 64 * 1024 if rate else left
        with open(path, "rb") as f:
            f.seek(start)
            try:
                while left > 0:
                    data = f.read(min(burst or 4096, left))
                    if not data:
                        break
                    self.wfile.write(data)
                    self.wfile.flush()
                    left -= len(data)
                    if not burst:
                        time.sleep(len(data) / rate)
                    burst = 0
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
        if args.verbose and seconds:
            sys.stderr.write("%s   bytes %d-%d: sent %d of %d\n" % (time.strftime("%H:%M:%S"), start, end, asked - left, asked))

    def live(self):
        """The clip over and over at about the speed it plays, like a channel that never ends."""
        with open(CLIP_TS, "rb") as f:
            data = f.read()
        self.send_response(200)
        self.send_header("Content-Type", "video/mp2t")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        if self.command == "HEAD":
            return
        piece = 188 * 64
        pause = CLIP_TS_SECONDS / (len(data) / piece) / 1.5      # a little faster than it plays, so the player can buffer
        try:
            while True:
                for at in range(0, len(data), piece):
                    self.wfile.write(data[at:at + piece])
                    time.sleep(pause)
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass


def main():
    global args
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8080)
    parser.add_argument("--channels", type=int, default=60)
    parser.add_argument("--movies", type=int, default=40)
    parser.add_argument("--series", type=int, default=12)
    parser.add_argument("--user", default="demo")
    parser.add_argument("--password", default="demo")
    parser.add_argument("--movie-speed", type=float, default=1.5,
                        help="how fast movies are sent, in times the speed they play; 0 for at once")
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    server.daemon_threads = True
    print(f"Mock panel on http://{args.host}:{args.port}  (sign in as {args.user} / {args.password})", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
