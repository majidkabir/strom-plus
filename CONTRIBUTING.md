# Contributing

Thanks for helping. This is a small hobby project, so the process is light.

## Before you start

- For anything larger than a small fix, open an issue first so we can agree on the approach.
- Bugs: say what you did, what you expected, what happened, and your iOS version.

## Set up

```sh
brew install xcodegen
xcodegen
open StromPlus.xcodeproj
```

The Xcode project is generated, so it is not in git. Change `project.yml`, not the project file.

Run with the launch arguments `-demo YES` to use built-in sample data instead of the network.
`-screen <name>` opens a tab and `-section <id>` scrolls to a card; see `Core/Demo.swift`.

## Pull requests

- Branch from `main`, keep a pull request to one change.
- CI must pass: it builds the app for the iOS Simulator. The result is also written to the `ci-logs` branch.
- For UI changes, push to a branch named `ui/<something>`. A workflow then captures every screen in light,
  dark and large-text modes and publishes the pictures to the `screenshots` branch. Add before and after
  pictures to the pull request.
- New screens need VoiceOver labels and must work in dark mode and with large text.
- Money is shown with `Format.kr`, energy with `Format.kWh`, times in Danish time (`Time.zone`).

## What not to add

- Tracking, analytics or accounts. The app keeps everything on the phone.
- Calls to services other than Energi Data Service and Eloverblik without discussing it first.
- Requests that hammer Eloverblik: it is a shared public service with rate limits. The app fetches only what is new.
