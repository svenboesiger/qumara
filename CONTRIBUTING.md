# Contributing

Thank you for helping. Qumara is maintained by one person in their free time, so answers can take a while.

## Issues

- Search the existing issues first.
- For a bug, add the app version, the device and system version, and the Matomo version. Say whether it also happens in Demo Mode.
- **Never post a token**, a server address you want to keep private, or visitor data. Settings → Copy Redacted Diagnostics removes tokens, but it contains the server's host name.

## Pull requests

- For anything bigger than a small fix, open an issue first, so you don't build something that won't be merged.
- One topic per pull request.
- Run `scripts/test.sh core` at least, and add a test for behaviour you change. If you change a screen, run `scripts/test.sh app` too.
- New texts need English and German. If you don't speak German, say so and leave it out.
- No third-party libraries in the app, no analytics, and no request to any server other than the user's own Matomo.
- If you used an AI tool, that's fine, but you need to understand and have tested what you submit.

How to build and test is in [docs/development.md](docs/development.md).

## Licence of your contribution

By opening a pull request you agree that your contribution is licensed under the [Mozilla Public License 2.0](LICENSE), and you confirm that you have the right to contribute it. You keep your copyright.

Be kind. Comments that attack people get removed.
