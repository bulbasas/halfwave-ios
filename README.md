# Halfwave for iPhone

Halfwave shows how caffeine, supplements and other substances you log rise and fade over the day. This repository holds the iPhone app
and what it is built from:

- `ios-app/` — the SwiftUI app, its widgets, unit and UI tests (XcodeGen project; see `ios-app/README.md`)
- `catalog/` — the offline library of substances and their sources
- `engine/vectors/` — reference vectors the Swift engine must reproduce

The files are exported from the main Halfwave repository; changes are made there and exported here.

Builds: the workflow `ios` tests on a simulator, `ios-testflight` signs and uploads to TestFlight.

The app is not medical advice. All rights reserved unless a file says otherwise.
