# House Cut

Native macOS video editor. Swift package, no Xcode project, no dependencies except the static LAME library in `Vendor/lame`.

## Editing video for the user

When asked to edit footage, drive the app; don't edit project files or call ffmpeg.

```bash
H="/Applications/House Cut.app/Contents/MacOS/HouseCut"
"$H" ctl '{"do":"help"}'      # every command
"$H" ctl '{"do":"import","paths":["/path/to/folder"]}'
```

`ctl` opens the app if it's closed and works on whatever project is open. Use absolute paths. Read `{"do":"project"}` first, `{"do":"wait"}` after imports, masks and voice cleanup, and look at the result with `{"do":"frame","at":12,"path":"/tmp/f.png"}`. If a command waits a long time, macOS may be asking the user for folder access.

## Code

- `Sources/HouseCutKit`: the engine. `Model` (project format), `Edit` (timeline operations and the transcript), `Motion` (camera moves, speed ramps, title animation), `Stretch` (sound at changing speeds), `Build` and `Render` (playback and compositing), `Voice`, `Subject` (masks, reframe), `Export`, `Store` (app state and undo), `Commands` (Claude's commands, socket, MCP).
- `Sources/HouseCut`: the interface. `Workspace` (layouts, shortcuts, actions), `TimelineCanvas`, `TextPanel`, `Panels`, `Root`, `Sheets`, `Updater`, `main`.
- `Sources/Checks`: the tests, one section per area.
- New project fields need a default so older projects still open. New user actions go through `Store` so they undo and Claude can use them.

## Scripts

- `scripts/errors.sh`: type-check in about 30 s. `scripts/test.sh [sections]`: checks. Both use the macOS 26 SDK (`scripts/env.sh`) because the 27 SDK needs Xcode's macro plugins.
- `scripts/build-app.sh [--install]`: builds `build/House Cut.app`.
- `scripts/release.sh X.Y.Z "notes"`: tests, builds, tags, pushes and publishes `House-Cut.zip`, which the in-app updater looks for. Release when the user asks for it.
- Test copies: set `HOUSECUT_HOME` to another folder so tests never touch the user's open project. Keep that folder and its media out of Documents, or macOS will stop and ask for access.
