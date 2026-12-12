# Folder DJ Kit

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/caeled)

A local-first DJ kit that grew out of a folder of music and one question:
"how hard would a small web page be?"

No accounts, no cloud, no uploads. Your files stay on your machine; the kit
just plays them well. Four pieces, each useful alone, better together:

## The pieces

### `player/` — the Folder Player
One HTML file. Open a folder of MP3/M4A files (or an `.xspf` playlist) and
play. It grew into a two-deck DJ player:

- **Deck A** with a now-playing pane that reads the album art and tags from
  inside each file (the parser is built into the page).
- **Deck B, the cue deck** — preview the next track, route it to a different
  output if your browser allows, then crossfade to it (adjustable fade).
- **Stream guest** — paste a YouTube / YouTube Music or Apple Music link and
  it plays in that service's own embedded player, in the page. Loading a
  stream pauses both decks so they don't talk over each other.
- Drag and drop a folder, files, or a playlist anywhere on the page.

### `player/Serve-DJ.ps1` / `Serve-DJ.cmd`
A tiny loopback-only web server (port 8945) that serves the player folder.
It exists because of a real lesson (below): YouTube's embedded player
refuses pages opened as plain files. Double-click `Serve-DJ.cmd`, and the
player opens at `http://127.0.0.1:8945/` — a real web address, on your
machine only. It finds the player page whether it is named
`folder-player.html` or `Folder Player.html`, steps aside if the server is
already running, and moves to the next port if its own is busy.

### `toolbox/` — the feeding tools
One PowerShell window (`file-toolbox.ps1`) with a folder picker and five
tools, plus the standalone scripts for two of them:

1. **Convert OGG + WMA** to MP3 or M4A (needs ffmpeg). Browsers can't play
   WMA; this makes the files that don't fit, fit.
2. **Strip track numbers** from filenames ("01 - Song.mp3" → "Song.mp3"),
   with a log and an undo file.
3. **Library Link Check** — a generalized link checker: one request per
   address, results saved to a CSV as it goes, safe to interrupt.
4. **Build XSPF Playlist** from a folder — relative paths, in name order.
5. **Speaker Switcher** — move Windows' output to a paired Bluetooth
   speaker (or back) without leaving the kit. The player follows Windows.

### `relay/` — DlnaRelay
A small .NET 8 console program that speaks DLNA/UPnP, the open protocol
Roku and smart TVs already understand:

- **Serve** a music folder on your home network so TVs and players can
  browse and pull from it.
- **Push** a folder to a TV or Roku in order — an `.xspf` playlist in the
  folder sets the playing order.

Build it with `dotnet build`, or see its own README for details.

## The YouTube lesson (worth reading before you file a bug)

The Stream guest works — with the services' own rules, which are not
symmetrical:

- **Apple Music** embeds play, in full, once you are signed in to Apple
  Music in their player. Signed out, you get previews.
- **YouTube** embeds play only the content whose owners allow embedding.
  Most ordinary YouTube (creator uploads, regular videos) allows it. Most
  *official music* on YouTube Music does not — the labels switch embedding
  off, and YouTube's player answers error 150. No page can override that;
  it is the owner's setting, not a bug in this one. The pane detects the
  refusal, says so in plain words, and offers a one-click door to the song
  on YouTube.
- A page opened as a **file** gets a different refusal (error 153): an
  embedded player introduces itself by its web address, and a file hasn't
  got one. That is what Serve-DJ is for.

The pane keeps a small step log under the player that records exactly what
happened — which build, how the link parsed, what the player reported.
When something refuses, the log names it. Breakage is the only honest
audit; the log is how this one audits itself.

## Shareware terms

Download it, use it, copy it, change it. If it was worth something to you,
the tip jar is at ko-fi.com/caeled — contribute what you think it was
worth. Nothing is locked and nothing nags.

Code is MIT (see LICENSE). Built by Steven Powell with Muse, December
2026, and proven the only way that counts: on the machine, with the music
playing.
