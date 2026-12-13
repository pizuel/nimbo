# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Purpose

**Nimbo FTP** (executable, targets and data folder keep the short name `Nimbo`; bundle id `app.nimbo.client`) is a native FTP / FTPS / SFTP client for macOS arm64 (minimum macOS 27) written in SwiftUI. UI language: Spanish first, English second. `PLAN.md` is the authoritative design spec (contracts, behaviour of the transfer engine, workstream ownership); read it before changing anything shared.

## Commands

Only the Command Line Tools are installed: never use `xcodebuild` or create Xcode projects. The project path contains a space ("FTP Client"), so always quote paths.

```
swift build                      # debug build (zero warnings expected in our code)
swift run Nimbo                  # launch the app (AppDelegate forces .regular activation policy)
swift test                       # unit tests (Swift Testing; XCTest is NOT available)
swift build -c release           # release build; binary dir: `swift build -c release --show-bin-path`
Scripts/vendor-libs.sh           # refresh Vendor/lib/*.a + libssh2 headers from /opt/homebrew
# Integration + packaging:
Scripts/test-servers/start.sh && NIMBO_IT=1 swift test --filter Integration; Scripts/test-servers/stop.sh
Scripts/bundle.sh                # => dist/Nimbo FTP.app (staged + signed in ~/Library/Caches/Nimbo-build/bundle-stage)
swift Scripts/make-icon.swift    # regenerates Packaging/AppIcon.icns (navy plate + orange square)
```

Installing after a change: `Scripts/bundle.sh`, then `ditto "$HOME/Library/Caches/Nimbo-build/bundle-stage/Nimbo FTP.app" "/Applications/Nimbo FTP.app"` (the signed copy is the staged one; `dist/Nimbo FTP.app` re-acquires Finder attributes from File Provider and fails `codesign --verify`, while `dist/Nimbo-FTP-<ver>.zip` verifies). Quit the running app first (`pkill -x Nimbo`).

Build products live in `.build/out/Products/{Debug,Release}` (Swift 6.4 build system layout). Resource bundles `Nimbo_NimboApp.bundle` and `Nimbo_NimboCore.bundle` sit next to the binary.

### Build environment gotchas (CLT only, repo under ~/Documents)

- `~/Documents` is File Provider synced, which adds extended attributes to build outputs and makes `codesign` fail intermittently ("resource fork, Finder information, or similar detritus not allowed"). Therefore `.build` is a **symlink** to `~/Library/Caches/Nimbo-build` (gitignored). On a fresh checkout run once: `mkdir -p ~/Library/Caches/Nimbo-build && ln -s ~/Library/Caches/Nimbo-build .build`.
- Swift Testing macros are sometimes "not found" on incremental builds with CLT only. `Package.swift` passes `-plugin-path .../CommandLineTools/usr/lib/swift/host/plugins/testing` to the test target when that directory exists; keep it.
- **No SwiftUI macro plugins with CLT only.** `@State` and `#Preview` do not compile ("plugin for module 'SwiftUIMacros' not found"). Use `@Local` (`DesignSystem/Local.swift`, macro-free wrapper over `State`) or `@StateObject` with `Box<T>` (`Browser/BrowserSupport.swift`). Never write `#Preview`. `@Observable`, `@Bindable`, `@Binding`, `@AppStorage`, `@Environment`, `@FocusState` are fine.
- Sub-agents and this shell cannot use `screencapture` (no screen-recording permission). For visuals run a DEBUG build with `NIMBO_SHOTS=<dir>` (the app writes PNGs of its own views, light and dark); `--demo` seeds a temp store with sample sites incl. host `mock`. Snapshots cannot render the sidebar list or the glass toolbar faithfully; real UI checks need the user.
- `ld: warning: search path '/Library/Developer/CommandLineTools/Developer/...' not found` lines come from the toolchain, not from our code; ignore them.

## Architecture map

```
Package.swift  CLAUDE.md  PLAN.md  VERSION  .gitignore
Vendor/lib/*.a                    libssh2, libcrypto, libssl (arm64, static; only .a files)
Sources/CCurlShim                 C shim over system libcurl (FTP/FTPS); typed wrappers for variadic curl_easy_setopt
Sources/CLibSSH2                  umbrella header CLibSSH2.h (+ vendored libssh2 headers) + shim.c; links the static libs
Sources/NimboCore                 (nonisolated by default)
  Contracts/                      Models, Errors, RemoteFileSystem, Security, Logging, CancellationFlag, Transfers, Bundle+NimboCore
  RemoteFileSystemFactory.swift   .ftp/.ftps -> FTPFileSystem, .sftp -> SFTPFileSystem, DEBUG + host "mock" -> MockRemoteFileSystem
  Mock/                           MockServer (shared in-memory tree + fault knobs) and MockRemoteFileSystem
  FTP/ SFTP/ Transfers/ Storage/ Local/   transports, queue engine, persistence, local FS
  Resources/{es,en}.lproj/CoreErrors.strings
Sources/NimboApp                  (MainActor by default)
  Contracts/AppContracts.swift    ProtocolLogStore + documented shared signatures; Contracts/Bundle+Nimbo.swift
  App/        NimboApp, AppServices (single shared services object), NimboCommands, WorkspaceActions
  Window/ Sidebar/ Sites/ Settings/ Security/ DesignSystem/ (Local.swift, NimboMark.swift logo)   Browser/ Queue/
  Resources/{es,en}.lproj/{App,Sites,Settings,Browser,Queue}.strings
Tests/NimboCoreTests              Swift Testing
```

Transport decision: FTP/FTPS through the system libcurl 8.7.1 (no sftp support there); SFTP through libssh2 1.11.1 + OpenSSL linked statically from `Vendor/lib` so the app is self-contained.

### How the app layers fit together

- `AppServices` (W5) owns `SiteStore`, `KnownHostsStore`, `TransferQueue`, `ProtocolLogStore`; `makeFileSystem` builds transports via `RemoteFileSystemFactory`. The browsing connection (`ConnectionSession`, W6) is separate from the pool the `TransferQueue` uses for transfers.
- Toolbar/menu → panes goes through `WorkspaceActions` (an `@Observable` of optional closures `refresh/newFolder/upload/download`, injected per window; `ConnectedWorkspaceView` sets them on appear and clears on disappear). Panes must not bind ⌘R / ⇧⌘N themselves. Shared prefs live in `SettingsKeys` (`workspace.showQueue`, `general.showHiddenFiles`, default local path).
- `TransferQueueModel.shared(for:)` installs `ConflictCoordinator` as `services.conflictResolver`; the workspace attaches `.conflictSheet()`.
- `TransferRequest` for folders: `localURL`/`remotePath` are the source folder and the destination folder itself, not parents; for files they are the full destination paths. Downloads write `name.nimbopart` then rename.
- SFTP host keys: the verifier is asked only for unknown keys (`known == nil`); a stored fingerprint that differs fails with `hostKeyMismatch` without prompting, so recovery is forgetting that host from the list in Settings → Seguridad (`KnownHostsStore.all()` feeds it). `HostKeyPromptCoordinator` queues requests one at a time.

### Workstream ownership (do not edit files owned by another workstream; ask the lead if a contract must change)

| WS | Owns |
|---|---|
| W0 | Package.swift, CLAUDE.md, .gitignore, VERSION, `NimboCore/Contracts/**`, `Mock/**`, `RemoteFileSystemFactory.swift`, `NimboApp/Contracts/**`, `Scripts/vendor-libs.sh`, bundle accessors |
| W1 | `CCurlShim/**`, `NimboCore/FTP/**`, `Tests/.../FTP/**`, `Scripts/test-servers/ftp_server.py`, `ftp.*` keys in CoreErrors.strings |
| W2 | `CLibSSH2/**`, `Vendor/**`, `NimboCore/SFTP/**`, `Tests/.../SFTP/**`, `Scripts/test-servers/sftp_server.py` |
| W3 | `NimboCore/Transfers/**`, `Tests/.../Transfers/**` |
| W4 | `NimboCore/Storage/**`, `NimboCore/Local/**` (+tests), `Packaging/**`, `Scripts/bundle.sh`, `make-icon.swift`, `test-servers/start.sh|stop.sh` |
| W5 | `NimboApp/{App,Window,Sidebar,Sites,Settings,Security,DesignSystem}/**`, `{App,Sites,Settings}.strings` |
| W6 | `NimboApp/{Browser,Queue}/**`, `{Browser,Queue}.strings` |

## SwiftUI pitfalls found in practice

- **Do not gate sheets on `controlActiveState`.** Presenting a sheet or closing the quick-connect popover flips the window's active state, which made the host-key sheet flicker in a loop. The host-key sheet is also `interactiveDismissDisabled` (only its buttons decide) and quick connect closes its popover before connecting.
- **One presentation per piece of state.** The pane delete confirmation is an `.alert`; the shared `PaneDialog` also drives `.sheet(item:)`, so the sheet binding must exclude `.delete` (an empty sheet covered the alert and blocked it).

## Concurrency rules

- Swift 6 language mode, strict concurrency, zero warnings in our code. NimboApp has `defaultIsolation(MainActor)`; NimboCore is nonisolated by default.
- Blocking C calls (curl, libssh2) only inside connection actors that use their own `DispatchSerialQueue` executor. One connection per concurrent transfer; never share a curl handle or SSH session between threads.
- Cancellation: `withTaskCancellationHandler` + `CancellationFlag` (Atomic) checked by curl's progress callback / libssh2 loops.
- No `@unchecked Sendable` without a comment explaining the invariant.
- `ProgressHandler` contract: report the ABSOLUTE position in the file (resume offset + bytes moved during the call); the mock does this.

## C interop rules

- curl only through the typed wrappers in `CCurlShim`; libssh2 macros through inline shims in `CLibSSH2`.
- Absolute FTP paths: encode the leading slash as `%2F` and percent-encode per segment.
- Redact `PASS ...` and passphrases in every protocol log.

## Security and storage policy

- Sites live in `~/Library/Application Support/Nimbo/sites.json` (mode 0600, dir 0700). **Never use the Keychain** (user decision).
- Passwords are obfuscated by default with the `obf1` scheme (AES-GCM, key in `master.key`). This is obfuscation, not real encryption at rest: whoever reads both files recovers the secrets. The UI and README must say so.
- Host keys in `known_hosts.json`, trust on first use with a prompt; a changed key is a red warning.
- Server-supplied names are untrusted: listings and anything that turns a name into a local path go through `SafeName.isSafe`, and download targets are opened with `SafeFile.openForDownload` (no symlinks, regular file, own user).
- Remote deletion always asks for confirmation; local deletion goes to the Trash, never permanent.
- Downloads (queue and drag to Finder) are marked with `Quarantine.mark`; any new download path must call it.
- Cancelling an upload deletes the remote file only if this job created it (`Job.createdRemoteFile`).
- `sites.json.bak` must not keep removed or re-protected secrets (`SiteStore.save`). Server-supplied sizes are clamped in `FileEntry` and summed with `addingClamped`.

## Localization

No String Catalogs. One `.strings` table per area in `es.lproj` and `en.lproj`, always with a Spanish default value:
`String(localized: "browser.column.name", defaultValue: "Nombre", table: "Browser", bundle: .nimboResources)`.
`Bundle.nimboResources` (app) and `Bundle.nimboCoreResources` (core) look in `Bundle.main.resourceURL/Nimbo_*.bundle` first and fall back to `Bundle.module`. No hardcoded user-facing strings. `RemoteError.errorDescription` is Spanish via the `CoreErrors` table.

## Vendored libraries

Refresh with `Scripts/vendor-libs.sh` (copies the arm64 Homebrew bottles with `cp -L`; never use `/usr/local/lib`, it is x86_64). The libs have minos 27.0, which is why the deployment target is macOS 27 (build from source to support macOS 26). Licenses go to `Packaging/Licenses`.

## Tests

Swift Testing only (`import Testing`). `MockRemoteFileSystem` / host `mock` (DEBUG) lets UI and the queue be developed without a server: `MockServer` is the shared in-memory tree with knobs `setLatency`, `setBytesPerSecond`, `setFailAfterBytes` (one-shot drop leaving a partial file), `setFailNextConnect`, `setTransientFailures(n)` (next n transfers fail transiently). Tests should create their own `MockServer()` for isolation. Integration servers (`Scripts/test-servers/start.sh|stop.sh`, then `NIMBO_IT=1 swift test`): FTP 2121, FTPS explicit 2122, FTPS implicit 2990, SFTP 2222, all `test/test` plus the client key `.testenv/keys/test_ed25519`. `start.sh` builds `.testenv/` (venv, cert, keys, fixtures incl. a 50 MB file; gitignored, ~82 MB, safe to delete) and runs one `ftp_server.py` process (three listeners, `--no-mlsd` for the LIST fallback) and `sftp_server.py` (asyncssh); each prints `READY`. Integration tests are `.enabled(if: NIMBO_IT == "1")`. Verified so far: FTP/FTPS/SFTP against these servers, and SFTP + drag and drop + delete by hand against a real server. Not verified: RSA/passphrase keys, IPv6, active-mode FTP, real IIS/DOS listings.

## Importing sites

File ▸ Importar sitios de FileZilla… (⇧⌘I) reads FileZilla's Site Manager XML (`FileZilla3` root). `FileZillaImporter` (NimboCore/Storage) maps Protocol 0/6 → FTP, 1 → SFTP, 3 → FTPS implicit, 4 → FTPS explicit; other protocols are counted as unsupported. Folders become `Site.folder` ("A / B"), `RemoteDir` is decoded from FileZilla's length-prefixed form, base64 passwords are decoded and re-sealed by `AppServices.importSites` (which skips duplicates by kind+host+port+user), `encoding="crypt"` passwords (master password) are dropped and reported. Note: FileZilla "FTP" (Protocol 0) imports as plain FTP, not opportunistic TLS. Only FileZilla XML is supported; other formats (Cyberduck plist, WinSCP ini) are not.

## Branding

App icon = navy `#102A48` plate with a centred orange `#EF6C4A` square (31.25 % of the plate), drawn by `Scripts/make-icon.swift`. The same mark appears as `NimboMark` at the leading edge of the window toolbar (user-approved placement).

## Known gaps

(Per-site timeout exists: `Site.timeoutSeconds` is optional on purpose, nil = 20 s and old `sites.json` files still decode; `SiteStore.resolve` maps it to `ConnectionConfig.connectTimeout`.)

Queue persistence across launches (`queue.json`) is not implemented; `LocalFileSystem` (W4) is not used by the browser, which has its own local disk helper; two windows share one conflict sheet; ⌘T tabs, Dock badge and completion notification are untested.

## Definition of done

No own warnings, `swift test` green, integration green when transports are touched, `Scripts/bundle.sh` and its `otool` self-containment check ok, UI checked in light and dark, new strings in both es and en.
