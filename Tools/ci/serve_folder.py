#!/usr/bin/env python3
"""Serves a folder over http on this machine only, for the Mac update test.

    serve_folder.py <folder> <port>

It does the job of `python3 -m http.server`. With that one running on CI's Mac, macOS
asked whether "Python" may find devices on local networks, in a box over the app the
tests were driving. With this one, which binds to this machine and looks nothing up, it
does not ask. Which step of the other brings the question up was not tracked down.
"""
import functools
import http.server
import socketserver
import sys


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    folder, port = sys.argv[1], int(sys.argv[2])
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=folder)
    with Server(("127.0.0.1", port), handler) as server:
        server.serve_forever()


if __name__ == "__main__":
    main()
