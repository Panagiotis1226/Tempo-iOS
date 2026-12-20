import os

/// What the player was asked to do and what VLC reported back, for reading in Console when a
/// stream misbehaves. Addresses are never written: they carry the viewer's sign-in.
let playerLog = Logger(subsystem: "app.tempo.player", category: "player")
