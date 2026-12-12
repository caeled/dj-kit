# DlnaRelay

Serve a folder of music from this computer to the DLNA players on your home
network — Roku Media Player, smart TVs, and friends — and push songs to a
player from here. One program, both halves of DLNA:

- **Serve** — the folder announces itself on the network as a music library.
  Open Roku Media Player (or your TV's media/DLNA input), pick
  "DlnaRelay - <folder name>", browse, and play.
- **Push** — the program finds the players on the network, you pick one,
  and it plays the folder's songs on it in order. If the folder holds an
  .xspf playlist, the playlist sets the order. Keys while pushing:
  N = next track, P = pause/resume, S = stop, Q = quit.

## Run it

Double-click DlnaRelay.exe, or from a console:

```
DlnaRelay                       (asks for the folder, then Serve + Push)
DlnaRelay both  D:\Music
DlnaRelay serve D:\Music
DlnaRelay push  D:\Music 8899
```

First run on Windows: the firewall will ask whether DlnaRelay may talk on
your private network. Say yes — that prompt is the whole point of the tool.
No admin rights are needed and nothing is installed; the program is the
folder it sits in. It keeps one small file, dlna-relay.json, beside the exe
so the library keeps the same network identity between runs.

Supported audio: MP3, M4A, OGG, FLAC, WAV, AAC — whatever the player on the
other end can decode is the real limit.

## Notes

- Serve and Push were verified live for the serving half (device
  description, library browsing, file and range streaming) on the build
  machine. Discovery rides on standard SSDP multicast; the first run on
  your own network, with a real TV answering, is the live check for the
  push half.
- A player that is off, asleep, or on a different network segment will not
  answer discovery. Guest Wi-Fi and AP isolation also hide players.
