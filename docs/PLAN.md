# Popcorn Time work plan

## Where the app stands (2026-12-27)

Working, with all tests passing:
- Splash, trending movie and TV shelves, detail pages, where-to-watch list, credits.
- `StreamFinder` searches Emberglow for torrents, picks the healthiest result, and returns a `Stream` with the infohash.
- `MoviePlayer` uses `StreamingResourceLoader` + PopcornTorrent to stream the torrent so playback can start before the file is complete.

Gaps:
1. The home screen lists only this week's trending titles, so a playable movie almost never appears.
2. "Still searching", "no copy found" and "the search failed" all look the same on the detail page.
3. A playback failure gives no way to try another result.

## How to use this
Paste ONE prompt at a time into OpenCode, opened in this folder. Use a new session for each step. Check "Done when" yourself, then commit.

---

## Step 0: Get a clean start (**YOU**)
1. Most of the app is not committed yet. Review `git status`, then commit it. Otherwise you can't undo a bad step.
2. Copy `Secrets.example.xcconfig` to `Secrets.xcconfig` and add your TMDB token. Without it the shelves only show an error.
3. Run the test command in `AGENTS.md`.

**Done when:** the tests pass, the shelves load in the simulator, and `git status` is clean.

---

## Step 1: Emberglow search (already done)
`StreamFinder` searches `https://search.emberglow.tech/search`, sorts by seeders, and returns a `Stream` with the infohash. Tests cover the healthiest result, size tie-break, magnet display name, and empty/failed searches.

**Done when:** tests pass and a detail page shows the Play button for a movie that has torrents.

---

## Step 2: Sequential streaming (already done)
`StreamingResourceLoader` starts PopcornTorrent from a reconstructed magnet, and once the local server is ready it answers AVPlayer range requests with real data.

**Done when:** a movie begins playing before the torrent is fully downloaded.

---

## Step 3: Explain what the search is doing

```text
Do step 3 of docs/PLAN.md.

Goal: the detail page says whether a torrent is being looked for, is ready, doesn't exist, or couldn't be checked.

Modify:
- StreamFinder.swift: throw when the Emberglow search fails. Return nil only when the search worked and nothing qualified.
- TitleDetailView.swift: show one of:
  - "Looking for a torrent..." with a progress indicator
  - the Play button
  - "No torrent found."
  - "Couldn't reach Emberglow." with Try Again
- Give Play the focus when it appears, unless the user has already moved.

If the view goes away, cancel the search and do not show an error for it.