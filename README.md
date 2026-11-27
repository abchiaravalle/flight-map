# Flight Map

A free, open source live flight tracker for iPhone, iPad and Mac. Native SwiftUI with Liquid Glass. No ads, no account, no tracking.

Every plane on the map comes from public, volunteer-run ADS-B networks. The app talks to them directly from your device. There is no server of ours in the middle and nothing about you is sent anywhere.

## What it does

- Live planes worldwide, moving smoothly between updates, colored by altitude, with separate shapes for jets, heavies, turboprops, light aircraft, helicopters, gliders, balloons and drones
- Tap a plane: flight number, airline, route with a progress bar and time to go, altitude, speed, heading, climb rate, the path it has flown, and a credited photo
- Search anything flying, anywhere: flight numbers (DL500), callsigns, tail numbers (N526DN), transponder codes, squawks (7700), airports and airlines
- Airports: live traffic counts, runways and current weather (METAR)
- Weather radar layer
- Filters (ground traffic, helicopters, gliders, military, altitude band, one airline)
- "Planes near me", nearest first, with an arrow toward each
- Feet or meters, knots / mph / km/h, nautical miles / miles / km

## Where the data comes from

| Source | Used for | License / terms |
|---|---|---|
| [adsb.fi](https://adsb.fi) | Live positions (main) | Open data, personal non-commercial use, credit with link. 1 request/second |
| [adsb.lol](https://adsb.lol) | Backup positions, flight paths | ODbL 1.0. 500 requests/day without a key |
| [Airframes](https://airframes.io) | Today's departure and destination, read from planes' own ACARS messages | Community data, public endpoint |
| [adsbdb](https://www.adsbdb.com) | Airline schedule routes by flight number (checked against where each flight actually took off; see below) | Free public API |
| [Planespotters.net](https://www.planespotters.net/photo/api) | Aircraft photos | Photo API terms: photographer credited next to the photo, photo links to its page, images never stored |
| [RainViewer](https://www.rainviewer.com/api.html) | Weather radar | Free for personal use, credit with link |
| [aviationweather.gov](https://aviationweather.gov/data/api/) | Airport weather | US government (NOAA), public domain |
| [OurAirports](https://ourairports.com/data/) | Airports and runways (bundled) | Public domain |
| [OpenFlights](https://openflights.org/data) | Airline names (bundled) | ODbL 1.0 |
| Apple Maps | Base map | Apple |

OpenSky Network is not used: its terms require a written license for any live app.

## Routes you can trust

Published routes are keyed by flight number, and airlines reuse flight numbers for different trips: in a live check of
12 flights the listed origin was wrong for 11. So the app reads where THIS flight took off from its own path (adsb.lol)
and checks every candidate route against it. Sources, best first: today's route from the plane's own ACARS messages
(Airframes), the airline schedule (adsbdb), and the airport the plane is visibly landing at right now. A destination is
shown only when the route's origin matches the real take-off and the plane is heading for it; nothing is carried over
from previous days. Otherwise the card shows the real take-off airport and how long ago it left (`RouteResolver` in
`Sources/Core/Geo.swift`, unit tested).

## Being a good citizen

- Stays under each network's published limits (`Sources/Core/FeedPlanner.swift`, unit tested): one request per second to adsb.fi, backs off on errors and honors `Retry-After`, touches adsb.lol's small daily allowance only when adsb.fi is resting.
- Asks only for the part of the world on screen, in circles sized to the view, and refreshes big areas less often.
- Stops all requests when the app is in the background.
- Sends a User-Agent with this repo's URL so the services can reach the project.
- Aircraft whose owners opted out of tracking (FAA LADD list and privacy ICAO addresses) are never shown, and their flight paths are never fetched.

Not for navigation. Coverage depends on volunteer receivers, so oceans and remote areas have gaps.

## Building

Needs Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open FlightMap.xcodeproj          # schemes: FlightMap (iPhone/iPad), FlightMapMac, FlightCoreTests
tools/build.sh tests              # core unit tests (decoders, coverage, rate limits, routes, units)
```

Set your own `DEVELOPMENT_TEAM` in `project.yml`. Launch with `-sample YES` to run on a bundled public snapshot with no network.

## License

Code: MIT. Bundled data keeps its own license (see the table above).
