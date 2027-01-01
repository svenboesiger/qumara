# Qumara – Stats for Matomo

Your [Matomo](https://matomo.org) analytics on iPhone, iPad and Apple Watch, with widgets, alerts and 23 reports. Your numbers go straight from your Matomo server to your device: no account, no server in between, no tracking.

[Download on the App Store](https://apps.apple.com/app/id6849055634) (free) · [Website](https://qumara.com) · [Support](https://qumara.com/support) · [Privacy policy](https://qumara.com/privacy)

<p>
  <img src="docs/images/overview.webp" width="300" alt="Overview of all sites with visits, revenue and trends">
  <img src="docs/images/what-changed.webp" width="300" alt="The card What Changed in Qumara">
  <img src="docs/images/widgets.webp" width="180" alt="Qumara widgets on an iPhone Home Screen">
</p>

## What it does

- **All your sites on one screen**, from as many Matomo servers as you like, with favourites and groups
- **Widgets** for the Home Screen, Lock Screen and StandBy, and an **Apple Watch** app with a complication
- **Dashboards** with trends, comparisons, goals, segments, shop figures, AI traffic, a visitor log and a world map
- **Alerts** for spikes, drops, missing traffic, new conversions and more, checked on your device
- **Siri, Shortcuts and Spotlight**, PDF reports, images and CSV export
- **Demo Mode** with sample data, so you can try everything without a server
- English and German

Works with Matomo 4.4 to 6.x, self-hosted or Matomo Cloud. Needs iOS or iPadOS 17, or watchOS 10.

## Where your data goes

Reading the code is the best way to check these claims. Good places to start:

| Claim | Where to look |
|---|---|
| Your token is stored in the Keychain | [`Security/TokenStore.swift`](Sources/QumaraCore/Security/TokenStore.swift) |
| Your token is sent only to your server, and how | [`Networking/`](Sources/QumaraCore/Networking) |
| Plain HTTP works only for local and Tailscale addresses, and only if you allow it | [`Security/HostSecurityPolicy.swift`](Sources/QumaraCore/Security/HostSecurityPolicy.swift) |
| Tokens are removed from errors and diagnostics | [`Security/TokenRedactor.swift`](Sources/QumaraCore/Security/TokenRedactor.swift) |
| Alerts are checked on the device, without a push server | [`Alerts/`](Sources/QumaraCore/Alerts) |
| iCloud sync is off by default, and what it syncs | [`Sync/`](Sources/QumaraCore/Sync) |

The app has no third-party libraries. One library, for snapshot tests, is used by the tests only.

## Build it

You need a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
open Qumara.xcodeproj
```

Choose the scheme `Qumara` and an iPhone simulator, run, and tap **Try Demo Mode**. To run it on your own device, see [docs/development.md](docs/development.md), which also covers the tests and the structure of the code.

The identifiers still start with `com.mejatto.ujelang`. "Ujelang" was the code name of the app, and the identifiers of a published app can't change.

## Help out

Bug reports, ideas and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first. Report security problems privately, as described in [SECURITY.md](SECURITY.md).

**Never post your Matomo token**, or a screenshot or address that shows it.

## Licence

The code is under the [Mozilla Public License 2.0](LICENSE). You may use, change and share it; if you distribute changed versions of these files, you have to share those changes under the same licence.

The name Qumara and the app icon are not covered by it. See [TRADEMARKS.md](TRADEMARKS.md). Other people's work in this repository is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Qumara is an independent app. It is not affiliated with, endorsed by or sponsored by Matomo or InnoCraft. Matomo is a trademark of its owner.
