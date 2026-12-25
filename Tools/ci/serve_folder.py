#!/usr/bin/env python3
"""Serves a folder over http on this machine only, for the Mac update test.

    serve_folder.py <folder> <port>

It does the job of `python3 -m http.server`, which on a Mac looks up the machine's own
name as it starts. macOS takes that for a search of the local network and puts a
question on the screen, over the app the tests are driving.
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
