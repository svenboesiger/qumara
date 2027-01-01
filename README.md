# Qumara – Stats for Matomo

Qumara is a native client for [Matomo](https://matomo.org), the open source web analytics platform, for iPhone, iPad and Apple Watch. It is written in Swift 6 and SwiftUI, talks directly to the Matomo Reporting API, and has no backend and no third-party runtime dependencies.

Version 1.3 is in the [App Store](https://apps.apple.com/app/id6849055634). `main` is the development version and can be ahead of it. Bug reports, ideas and pull requests are welcome: see [Contributing](#contributing).

<p>
  <img src="docs/images/overview.webp" width="200" alt="Overview of all sites with visits, revenue and trends">
  <img src="docs/images/dashboard.webp" width="200" alt="Dashboard of one site with a chart of visits and key figures">
  <img src="docs/images/visitor-log-dark.webp" width="200" alt="Visitor log in dark mode, with the actions of each visit">
  <img src="docs/images/widgets.webp" width="200" alt="Qumara widgets on an iPhone Home Screen">
</p>
<p>
  <img src="docs/images/ipad.webp" width="600" alt="Dashboard on an iPad with the list of sites in a sidebar">
  <img src="docs/images/watch.webp" width="200" alt="Figures of one site on an Apple Watch">
</p>

All pictures show sample data.

## What the app does

- **Overview** of all sites of a Matomo server, with favourites and groups. Several servers can be set up.
- **Dashboard** for each site: trends, comparison with the period before, goals, ecommerce, saved segments, annotations, page speed, a visitor log and a world map.
- **Reports**: 23 built-in ones, defined in [`BreakdownDescriptor.swift`](Sources/QumaraCore/Models/BreakdownDescriptor.swift), plus custom dimensions, campaign and AI reports that the server describes through `API.getReportMetadata`.
- **Widgets** for the Home Screen and Lock Screen, a Control Center button, and a Watch app with complications.
- **Alerts** for spikes, drops, missing traffic, conversions and more. They are evaluated on the device during background refresh; there is no push server.
- **System integration**: App Intents for Siri and Shortcuts, Spotlight, PDF and CSV export.
- **Questions about a site's figures**, answered by Apple's on-device model (iOS 26 and later, where available).
- **Demo Mode** with fixed sample data, which needs no server.

The app is in English and German. It supports Matomo 4.4 to 6.x, and iOS 17, iPadOS 17 and watchOS 10 or later.

## Getting started

You need a Mac with a current Xcode, including the iOS and watchOS components, and [XcodeGen](https://github.com/yonaskolb/XcodeGen). You don't need an Apple developer account for the simulator, or a Matomo server.

```bash
git clone https://github.com/svenboesiger/qumara.git
cd qumara
xcodegen generate
open Qumara.xcodeproj
```

Choose the scheme `Qumara` and an iPhone simulator, run, and tap **Try Demo Mode**.

`project.yml` is the source of the Xcode project, so change settings there. To run the app on your own device you need your own identifiers: see [docs/development.md](docs/development.md#on-your-own-device).

## Architecture

The logic is in a Swift package without any screens. The app, the widgets and the Watch app are built on top of it.

| Folder | What is in it |
|---|---|
| [`Sources/QumaraCore`](Sources/QumaraCore) | Models, Matomo requests, cache, Keychain, alerts, sync, demo data |
| [`Sources/QumaraDesign`](Sources/QumaraDesign) | Colours, type and shared styles |
| [`Qumara`](Qumara) | The iPhone and iPad app. It also builds with Mac Catalyst, which is not released. |
| [`QumaraWidget`](QumaraWidget) | Widgets and the Control Center button |
| [`QumaraWatch`](QumaraWatch), [`QumaraWatchWidget`](QumaraWatchWidget) | Watch app and its complications |
| [`Shared/Intents`](Shared/Intents) | App Intents used by the app and the widgets |
| [`Tests/QumaraCoreTests`](Tests/QumaraCoreTests) | Tests of the core, with Swift Testing |
| [`QumaraTests`](QumaraTests) | Tests of the app, with XCTest and snapshot images |

Good places to start reading:

- **Requests:** [`MatomoRequestBuilder`](Sources/QumaraCore/Networking/MatomoRequestBuilder.swift) makes every request to `index.php?module=API`, and [`MatomoAPIClient`](Sources/QumaraCore/Networking/MatomoAPIClient.swift) has one method per API call. The network sits behind the `HTTPTransport` protocol, so tests use made-up answers.
- **Storage:** [`SnapshotCache`](Sources/QumaraCore/Storage/SnapshotCache.swift) keeps the last answers as JSON files in the App Group container, which the app and its widgets share. Visitor log entries are never written to disk.
- **Widgets and Watch:** [`WidgetDataLoader`](Sources/QumaraCore/Widgets/WidgetDataLoader.swift) decides between cached, fresh and sample data.
- **Alerts:** [`BackgroundRefresher`](Sources/QumaraCore/Alerts/BackgroundRefresher.swift) fetches the figures and [`AlertEvaluator`](Sources/QumaraCore/Alerts/AlertEvaluator.swift) checks the rules.
- **Screens:** [`RootNavigationView`](Qumara/App/RootNavigationView.swift) and [`AppState`](Qumara/App/AppState.swift).

The identifiers start with `com.mejatto.ujelang`, after the app's old code name. They can't change, because installed apps depend on them.

## Security and privacy

Qumara handles access tokens, so these rules apply to every change:

| Rule | Where it is implemented |
|---|---|
| Tokens are stored in the Keychain | [`TokenStore.swift`](Sources/QumaraCore/Security/TokenStore.swift) |
| By default, tokens are sent in the body of a POST request, not in the address | [`MatomoRequestBuilder.swift`](Sources/QumaraCore/Networking/MatomoRequestBuilder.swift) |
| Redirects are followed only to the same scheme, host and port | [`URLSessionTransport.swift`](Sources/QumaraCore/Networking/URLSessionTransport.swift) |
| Plain HTTP works only for local and Tailscale addresses, after the user allows it | [`HostSecurityPolicy.swift`](Sources/QumaraCore/Security/HostSecurityPolicy.swift) |
| Tokens are removed from errors and diagnostics | [`TokenRedactor.swift`](Sources/QumaraCore/Security/TokenRedactor.swift) |
| iCloud sync is off until the user turns it on | [`Sync/`](Sources/QumaraCore/Sync) |
| No cloud models and no map services, and no visitor log data in exports or prompts | [`SourceGuardTests.swift`](Tests/QumaraCoreTests/SourceGuardTests.swift) |

Please report security problems privately, as described in [SECURITY.md](SECURITY.md).

## Tests

```bash
scripts/test.sh core     # the core package, the fastest
scripts/test.sh app      # app and snapshot tests on iPhone and iPad simulators
scripts/test.sh          # all tests, and the Mac and Watch builds
```

The snapshot images were recorded on iOS 26.5 simulators and can differ on other versions. There is no CI for the app, so please run the tests on your Mac. Details are in [docs/development.md](docs/development.md#tests).

## Contributing

Code is only one way to help. These are useful, too:

- Trying the app with your Matomo version, plugins and permissions, and reporting what doesn't work
- Reports on VoiceOver, large text and other accessibility settings
- Corrections to the English and German texts
- Ideas for reports or widgets you miss

Look through the [open issues](https://github.com/svenboesiger/qumara/issues), or [open a new one](https://github.com/svenboesiger/qumara/issues/new/choose). For anything bigger than a small fix, please open an issue before you write code. [CONTRIBUTING.md](CONTRIBUTING.md) has the rules for pull requests. The most important ones: no third-party libraries in the app, no analytics, and no requests to any server other than the user's own Matomo.

**Never post your Matomo token**, or a screenshot or address that shows it.

## Licence

The code is under the [Mozilla Public License 2.0](LICENSE). If you distribute changed versions of these files, you have to share those changes under the same licence.

The name Qumara and the app icon are not covered by it: see [TRADEMARKS.md](TRADEMARKS.md). Other people's work in this repository is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Qumara is an independent app. It is not affiliated with, endorsed by or sponsored by Matomo or InnoCraft. Matomo is a trademark of its owner.

[Website](https://qumara.com) · [Support](https://qumara.com/support) · [Privacy policy](https://qumara.com/privacy)
