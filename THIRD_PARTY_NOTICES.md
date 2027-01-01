# Third-party notices

## In the app

**Country outlines**, `Sources/UjelangCore/Resources/world-110m.json`. Made from [Natural Earth](https://www.naturalearthdata.com), "Admin 0 – Countries" at 1:110m, which is in the [public domain](https://www.naturalearthdata.com/about/terms-of-use/).

- Source: `geojson/ne_110m_admin_0_countries.geojson` of [nvkelso/natural-earth-vector](https://github.com/nvkelso/natural-earth-vector), SHA-256 `6866c877d39cba9c357620878839b336d569f8c662d3cfab4cb1dbe2d39c977f`.
- Made with `python3 -I scripts/make-world-map.py <source file>`. Coordinates are rounded and Antarctica is left out.
- The borders are Natural Earth's de facto borders at that scale.

The app contains no third-party code.

## In the tests only

Fetched by Swift Package Manager, not part of this repository or of the app:

| Package | Licence |
|---|---|
| [swift-snapshot-testing](https://github.com/pointfreeco/swift-snapshot-testing) | MIT |
| [swift-custom-dump](https://github.com/pointfreeco/swift-custom-dump) | MIT |
| [swift-issue-reporting](https://github.com/pointfreeco/swift-issue-reporting) | MIT |
| [swift-syntax](https://github.com/swiftlang/swift-syntax) | Apache 2.0 with Runtime Library Exception |
