# EmacsCtl

A macOS menu-bar app to control a long-running Emacs daemon, register
EmacsCtl as the default opener for selected file types, and route opens
into a running Emacs session via `emacsclient`.

It also acts as a URL handler for `org-protocol://` (registered via
`CFBundleURLSchemes` in `Info.plist`) and forwards captures to Emacs:

- `org-protocol://...` URLs are handed to `OrgUrlProcessor` and dispatched
 to `emacsclient`, so you don't need an AppleScript shim.
- `emacsctl://...` URLs are handled by `EmacsCtlUrlProcessor`, currently
 used to display actionable notifications (`emacsctl://notify?...`).
- `org-protocol://roam-ref?...` opens a small editable capture window
  (`OrgRoamCaptureWindow`) that lets you tweak the captured content
  before it's forwarded to Emacs.

## Stack

- **Language / UI:** Swift + Objective-C, AppKit, xib-based windows
- **Bundle ID:** `com.tctony.EmacsCtl` (LaunchHelper: `com.tctony.EmacsCtl.LaunchHelper`)
- **Deployment target:** macOS 13.5
- **Dependencies (CocoaPods):** Sparkle (auto-update), MASShortcut (global hotkey)
- **Update feed:** `https://tctony-labs.github.io/EmacsCtl/update.xml` (Sparkle)
- **Version source of truth:** `version.xcconfig` (`EMACSCTL_VERSION`)

## Layout

- `EmacsCtl/` — main app (AppDelegate, EmacsControl, ConfigStore, UI/, OC/)
- `LaunchHelper/` — login-item helper used to start the app at login
- `EmacsCtl.xcworkspace` — the workspace to open (uses Pods)
- `XCConfig/` + `version.xcconfig` — build settings and version
- `justfile` — version-bump helper
- `assets/` — README screenshots
- `Pods/`, `Podfile`, `Podfile.lock` — CocoaPods

## Build

```bash
xcodebuild -workspace EmacsCtl.xcworkspace -scheme EmacsCtl \
  -configuration Debug -destination 'platform=macOS' MACOSX_DEPLOYMENT_TARGET=13.5 build
```

Open `EmacsCtl.xcworkspace` in Xcode for normal development.

The EmacsCtl scheme copies local archives to `/Applications/EmacsCtl.app`,
overwriting any installed copy. Use `CI=true xcodebuild ... archive` to
test distribution signing locally without installing the archive.

### Debug vs release identity

Local Debug and Release builds use Apple Development signing (team
`NSWMLDGCEZ`) for EmacsCtl and LaunchHelper. CI archives and exports the
app with Developer ID Application signing, including Sparkle's embedded
executables. The DMG job packages the signed app unchanged.

Debug and Release have separate identities:

- **Bundle ID** `com.tctony.EmacsCtl.debug` (release: `com.tctony.EmacsCtl`)
- **Product name** `EmacsCtl Debug` — so the `.app`, the process, and the
  name shown in System Settings → Accessibility / Login Items read
  `EmacsCtl Debug`. The Swift module name is pinned back to `EmacsCtl`
  (`PRODUCT_MODULE_NAME`) so the generated `EmacsCtl-Swift.h` still
  matches the `#import` in the Obj-C sources.

Because the IDs and names differ, the Debug and release apps can run at
the same time and would both grab the global hotkey and run
window-restore. So after building the Debug app, **kill any running
instance before launching it**:

```bash
DEV_APP="$(find "$HOME/Library/Developer/Xcode/DerivedData" \
  -path '*/Build/Products/Debug/EmacsCtl Debug.app' -type d -print0 |
  xargs -0 ls -td | head -n 1)"

# Process names differ now, so each build can be targeted on its own:
pkill -x EmacsCtl              # release
pkill -x "EmacsCtl Debug"     # a previous Debug instance
open "$DEV_APP"
```

## External open testing

A plain `open emacsctl://...` routes to whichever app LaunchServices has
registered as the default scheme handler (often the release app in
`/Applications`). Target the freshly built Debug app explicitly:

```bash
DEV_APP="$(find "$HOME/Library/Developer/Xcode/DerivedData" \
  -path '*/Build/Products/Debug/EmacsCtl Debug.app' -type d -print0 |
  xargs -0 ls -td | head -n 1)"

open -g -a "$DEV_APP" \
  'emacsctl://notify?title=Test&body=Noop&actionType=noop'
```

Use `-a` to bypass the default URL-scheme handler and reuse the running
Debug instance.

Test file-open routing the same way, especially after changes to focusing or
file-extension handling:

```bash
DEV_APP="$(find "$HOME/Library/Developer/Xcode/DerivedData" \
  -path '*/Build/Products/Debug/EmacsCtl Debug.app' -type d -print0 |
  xargs -0 ls -td | head -n 1)"

pkill -x "EmacsCtl Debug"
open -a "$DEV_APP" "$PWD/README.md"
```

This verifies the `openFile` path against the freshly built Debug app instead
of whichever app LaunchServices would choose for the file type.

## Config

Persisted settings are split between two JSON files. Their paths are independent
of the bundle ID, so the Debug and release builds **share the same config**.

- `~/.config/emacsctl/config.json` stores shareable behavior: `focusCode`,
  `fileExtensions`, and `gitOpenFunction`. It may be a symlink; writes preserve
  the link and external changes to its resolved target are watched.
- `~/.config/emacsctl/local.json` stores machine-local state: `pidFile`,
  `installDir`, `serverFile`, `autoRestoreLayout`, `launchAtLogin`,
  `didShowSettingOnFirstLaunch`, and `savedWindowLayout`.

- `EmacsCtl/ConfigStore.swift` is the single entry point. `ConfigStore`
  exposes the settings; `ConfigFile` (file-private in the same file) is
  the JSON-backed store and is the on-disk source of truth.
- If `local.json` does not exist, the app splits the old combined `config.json`;
  the existence of `local.json` marks migration completion.
- "Reset data" clears all settings by writing empty shared and local files.

Read the current config directly when you need it:

```bash
cat ~/.config/emacsctl/config.json
cat ~/.config/emacsctl/local.json
```

## Logs

EmacsCtl writes its log to `~/.cache/emacsctl.log`. The implementation
lives in `EmacsCtl/Logger.swift`: the path is fixed at
`homeDirectoryForCurrentUser/.cache/emacsctl.log` and the `.cache`
directory is created automatically if missing. Use `Logger.logFilePath`
in code to obtain the path.

- Each line is formatted as
  `[timestamp] [level] [filename:line] function - message`, where level
  is one of `DEBUG` / `INFO` / `WARN` / `ERROR`.
- Debug builds also `print` to the Xcode console (see the `#if DEBUG`
  branch in `Logger.swift`).

Tail the log live:

```bash
tail -f ~/.cache/emacsctl.log
```

Filter for window-restore activity:

```bash
grep -E "needsRestore|Restored" ~/.cache/emacsctl.log | tail
```

## Release procedure

1. **Make sure git is clean.** `git status` must show no uncommitted changes.
2. **Sync with remote.** `git pull --rebase --tags origin <branch>` to
   ensure local is up to date (including tags) before releasing.
3. **Update `README.md` for new features if necessary.** Review the commits
   since the last version tag (`git log $(git describe --tags --abbrev=0)..HEAD --oneline`) and
   if any of them introduce user-visible features or behaviour changes that
   are not yet reflected in `README.md` (especially the Features section),
   update it as part of the version bump. Use the format: a short sentence
   or title as the top-level bullet, with several sub-bullets for details.
   Skip this step only when the commits are purely internal (refactors, CI,
   chores, doc-only tweaks).
4. **Bump the version** using `just bump <level>` (`patch` / `minor` / `major`).
   If the level is unclear from the user's request, ask before running.
   ```bash
   just bump patch
   ```
   This rewrites `EMACSCTL_VERSION` in `version.xcconfig`.
5. **Commit and tag.** Stage the version change (and any README updates
   from step 3), commit, then create the matching `v<version>` tag:
   ```bash
   git add version.xcconfig README.md
   git commit -m "bump version to <version>"
   git tag v<version>
   ```
6. **Confirm before pushing unless the user explicitly requested a release.**
   An explicit release request authorizes pushing the release branch and tag;
   proceed without asking for confirmation again. Otherwise, show the exact
   `git push` commands and wait for explicit approval before pushing.
7. **Push branch and tag** (authorized by the release request or confirmation):
   ```bash
   git push origin HEAD
   git push origin v<version>
   ```
