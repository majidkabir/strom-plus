# Strøm+

[![CI](https://github.com/majidkabir/strom-plus/actions/workflows/build.yml/badge.svg)](https://github.com/majidkabir/strom-plus/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

An unofficial, open-source iOS app for Danish households: the full electricity price every 15 minutes, your own usage from DataHub, and plain advice on when to run the dishwasher, the washing machine or charge the car. Built with SwiftUI and Swift Charts.

<p>
  <img src="docs/screenshots/now.png" width="200" alt="The price clock: the next 24 hours around the price now">
  <img src="docs/screenshots/plan.png" width="200" alt="Cheapest time to run each appliance">
  <img src="docs/screenshots/usage.png" width="200" alt="Usage per hour coloured by price">
  <img src="docs/screenshots/insights.png" width="200" alt="Timing score and savings">
</p>

Screenshots use built-in sample data.

## Features

- **Now:** a 24-hour price clock of the coming day (a ray per quarter, noon at the top, daylight and night on an inner ring, the cheapest hour marked) with the full price of a kWh in the middle (spot, your grid tariffs, Energinet, elafgift, your supplier's add-on and VAT), how long to wait for a cheaper hour, and today and tomorrow in 15-minute or hourly bars
- **Plan:** the cheapest start for each appliance, with "ready by" for the car, the delay to dial into a delay-start timer, what you save, and a reminder when it's time
- **Usage:** your meter data per 15 minutes, hour, day, month and year, coloured by the price you paid, with the price line above
- **Insights:** a timing score, what you could save a month, your big loads (EV, dryer, dishwasher) and what each would have cost at the best time, your usage by hour of day against price, and always-on use
- **Home battery and solar panels:** your own past year replayed with a battery or with panels on your own roof (measured from Denmark's laser scan, best sides first, or set by hand), real weather for your area, what it saves a year and when it pays back, and a moving picture of each day: sun, panels, battery and grid
- **Widgets:** the price clock on the home screen and the lock screen, with the cheapest hour to wait for
- **Home Assistant and evcc** (only if you already run them): sends evcc the car's charging goal and your exact price (a formula built from your own tariffs, checked against evcc's own price), prices each charge evcc records, lets Home Assistant start an appliance at its cheapest minute, and shows today's use from your meter reader before Eloverblik has it. Found on the Wi-Fi with Bonjour; Home Assistant sign-in on its own page
- Works without an Eloverblik token too: live prices and the planner

## Where the data comes from

| Data | Source |
| --- | --- |
| Spot prices | [Energi Data Service](https://www.energidataservice.dk) (Energinet), `DayAheadPrices` (15 min, from Oct 2025) and `Elspotprices` (hourly, before) |
| Your usage | DataHub through the [Eloverblik customer API](https://api.eloverblik.dk/customerapi/index.html), with a token you create on eloverblik.dk |
| Grid tariffs, Energinet tariffs, elafgift, subscriptions | Eloverblik `getcharges` for your meter |
| Supplier add-on and subscription | You enter them in Settings |

The app talks only to those two services, and to your own Home Assistant and evcc on your home network if you connect them. Tokens stay in the Keychain, data is cached on the phone.

## Build and run

Requirements: Xcode 26 or later, iOS 17 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/majidkabir/strom-plus.git
cd strom-plus
brew install xcodegen
xcodegen            # creates StromPlus.xcodeproj from project.yml
open StromPlus.xcodeproj
```

Set your own Team under Signing & Capabilities and change `com.majidkabir.stromplus` (and its `.widget` and `group.` forms, also in `Shared/SharedState.swift`) to your own identifiers.

To try the app with sample data, add the launch arguments `-demo YES`. `-screen` opens a tab (`now`, `plan`, `usage-quarter`, `usage-hour`, `usage-day`, `usage-month`, `usage-year`, `insights`, `settings`, `onboarding`).

To install on your own iPhone through TestFlight from GitHub Actions, see [docs/TESTFLIGHT.md](docs/TESTFLIGHT.md).

## Project layout

| Path | What is in it |
| --- | --- |
| `StromPlus/Core` | Eloverblik client, data store and cache, analysis, planner, demo data |
| `StromPlus/UI` | Screens: Now, Plan, Usage, Insights, Settings, and the charts |
| `StromPlusWidget` | Home-screen and lock-screen widget |
| `Shared` | Prices, tariffs and formatting used by both the app and the widget |
| `.github/workflows` | CI build, simulator screenshots, TestFlight upload |

## How the numbers are worked out

- Price of a kWh = (spot + all tariffs) × 1.25 VAT + supplier add-on. Tariffs come per hour or per quarter from Eloverblik.
- Past periods use the tariffs Eloverblik returns today (the oldest one it has stands in for earlier dates).
- Hourly meter data is spread evenly over its four quarters.
- **Timing score:** 50 means you paid the plain average price over the period; every 4 % below average adds 10 points.
- **Big loads:** runs of 15-minute slots at least 1.2 kW above the day's always-on level. The saving is what the same run would have cost starting at the cheapest time within 12 hours.

## Contributing

Issues and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). Not affiliated with Energinet, DataHub or any electricity company.
