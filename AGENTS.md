# Popcorn Time: standing rules

A tvOS 18 app in SwiftUI. It shows what is popular and where to watch it legally (TMDB and JustWatch data), and plays movies by searching torrent indexes and streaming them sequentially.

## Scope
- The app can search torrent indexes and stream selected torrents.
- Playback uses a sequential download approach (piece priority) so AVPlayer can start before the file is complete.
- Third-party packages and libraries are allowed when they are the practical way to implement torrent streaming.
- A year in a file or torrent name proves nothing by itself. Prefer matching against known metadata when filtering.
- Do not get around bot checks, logins or rate limits. Report the block and stop.

## Layout
- `PopcornTime/App`: entry point. `Models`: plain value types. `Services`: network code, no UI.
- `PopcornTime/Features/<Name>`: one folder per screen. `Components`: shared views.
- `PopcornTimeTests`: Swift Testing (`@Test`, `#expect`), not XCTest.
- Xcode includes new files in `PopcornTime/` and `PopcornTimeTests/` automatically. Do not edit `project.pbxproj`.
- `docs/examples` is reference code, not part of the app.

## Style: match the existing code
- Services are `Sendable` structs whose network calls are closure properties, so tests can replace them. Tests never use the network.
- Models are `@MainActor @Observable final class`. Swift 6 mode, no warnings.
- Short doc comments that explain why. Plain, friendly wording on screen.
- Keep the TMDB and JustWatch credits.

## Technical facts
- AVPlayer cannot play MKV, AVI or WebM. Prefer MP4 and M4V files when possible.
- Never give AVPlayer the path of a file that is still downloading. Use an `AVAssetResourceLoaderDelegate` (see `StreamingResourceLoader`) so the player requests ranges and the torrent engine prioritizes those pieces.
- Use `Button` or `NavigationLink` so the remote can focus items, never `onTapGesture`.
- tvOS can delete anything the app stores. Use the Caches directory.
- Never print, commit or hard-code the TMDB token. It lives in `Secrets.xcconfig`, which git ignores.

## Working method
- Prefer writing the smallest working change over further research.
- If a third-party library’s public API does not match the ideal design, use the closest working public method instead of implementing your own.
- Do not implement peer protocol, Bencode, piece downloading, or a custom torrent client when a package is available.
- After two research tool calls on the same topic, stop researching and write code or explain the blocker.
- Do only the requested step of `docs/PLAN.md`. Read the files involved first, then make the smallest change.
- Do not guess an API. Check the SDK or existing code, and say when you are unsure.
- Never weaken or delete a test to make it pass. Change one only when the step changes that behavior.
- If the same fix fails twice, stop and explain.
- Run this before finishing, and show the result:

      xcodebuild test -project PopcornTime.xcodeproj -scheme PopcornTime -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' -derivedDataPath build CODE_SIGNING_ALLOWED=NO

- Finish with: files changed, test results, anything unverified.