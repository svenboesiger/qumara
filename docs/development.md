# Development

## What you need

- A Mac with a current Xcode, including the iOS and watchOS components. The iOS app contains the Watch app.
- For the app tests, the iOS 26.5 simulator (Xcode → Settings → Components). The snapshot images were recorded on it.
- About 160 MB for the download, mostly snapshot images.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen). `project.yml` is the source of `Ujelang.xcodeproj`: change settings there and run `xcodegen generate`. XcodeGen writes the name of your download folder into `project.pbxproj`; if that is the only change, leave it out of your commit.

For the simulator you need no Apple developer account. If Xcode asks for a team, use the signing options of `scripts/test.sh`.

## On your own device

The bundle identifiers and the team belong to the published app, so you need your own:

1. In `project.yml`, set `DEVELOPMENT_TEAM` to your team and replace `com.mejatto.ujelang` with an identifier of yours, everywhere it appears.
2. Replace the same identifier in `Sources/UjelangCore/Configuration/UjelangIdentifiers.swift` and in the `*-Mac.entitlements` files.
3. Run `xcodegen generate`.

App Groups and iCloud sync may need a paid Apple developer account. Please keep these changes out of pull requests.

## Structure

| Folder | What is in it |
|---|---|
| `Sources/UjelangCore` | Models, Matomo requests, cache, Keychain, alerts, sync, demo data. No screens. |
| `Sources/UjelangDesign` | Colours, type and shared styles |
| `Ujelang` | The app for iPhone and iPad; it also builds for the Mac with Mac Catalyst, which is not released |
| `UjelangWidget` | Widgets and the Control Center button |
| `QumaraWatch`, `QumaraWatchWidget` | Watch app and complications |
| `Shared/Intents` | App Intents used by the app and the widgets |
| `Tests/UjelangCoreTests` | Tests of the core |
| `UjelangTests` | Tests of the app, with snapshot images |

Notes such as "M5.4" in comments refer to internal plans that are not in this repository.

## Tests

```bash
scripts/test.sh core     # swift test, the fastest
scripts/test.sh app      # app tests on iPhone and iPad simulators, in English and German
scripts/test.sh mac      # unsigned Mac build
scripts/test.sh watch    # unsigned Watch builds
scripts/test.sh          # all of it
```

Tests use made-up answers and never contact a server.

The snapshot tests compare screens with the images in `UjelangTests/__Snapshots__`. These were recorded on an iPhone 17 Pro and an iPad Pro 13-inch (M5) simulator with iOS 26.5; on others they can fail without a fault in your code. To record them again, set `UJELANG_RECORD_SNAPSHOTS=1` in the scheme's test environment. Please add only images your change affects.

## How Qumara talks to Matomo

All requests go to `<your server>/index.php?module=API&format=JSON`. There are three ways to send the token:

1. In the body of a POST request. This is the default, and Matomo 5 and later expect it.
2. As an `Authorization: Bearer` header. Tried if the first way is refused.
3. In the address. Only if the user chooses it, for old servers.

Public servers need HTTPS. Plain HTTP works only for local and Tailscale addresses, after the user allows it for that server.

Visitor Log entries are shown on screen and never written to disk.

## Checks that need a device

The simulator can't show whether the app and its widgets share the Keychain. On a signed build, add a server, then a Site Visits widget set to it. The widget has to show live numbers and not "Token missing".
