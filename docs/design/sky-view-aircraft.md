# Sky View: live aircraft layer

Extends phase 1 (`sky-view-phase-1.md`), which kept aircraft and feed-backed layers out of scope and promised a map with
no network use. That promise still holds while this layer is off, which is the default.

## Source and licence

Aircraft come from the adsb.lol open API, `GET https://api.adsb.lol/v2/point/{lat}/{lon}/40`. Its data is published
under the Open Database License (ODbL) 1.0. The map shows "Aircraft data: adsb.lol, available under the Open Database
License (ODbL) 1.0." in the opt-in notice, the About dialog, each aircraft's details and the panel. Without a key the
API allows 500 requests a day per IP; over that it answers 429 with `Retry-After`.

OpenSky Network was not used: its terms limit use to research and non-commercial purposes and forbid making the data
available to others.

## Privacy

- Off by default. The first time it is turned on, a notice explains what is sent and to whom, and nothing is fetched
  unless it is accepted. A stored "on" without the accepted notice stays off.
- The request names only the 0.1° `CoarseLocation` cell with exactly one decimal; the precise fix is never used.
  adsb.lol sees that cell and the phone's IP address. Nothing goes to WRFCoin.
- The client is its own Dio with no interceptors, so the app's session headers cannot reach a third party. Tests pin
  the exact URL and the absence of `Authorization`, `Cookie` and `x-api-key`.
- Only callsign, ICAO address, altitude, track and speed are kept.

## Lifecycle and rate

Polls every 15 s only while the layer is on, the app is in the foreground, no other page, dialog or sheet covers the
map, and a cell is known. Pausing cancels the timer and any request in flight. A 429 stops requests until
`Retry-After` (1 min to 24 h; 1 h without the header). That deadline is stored on the phone, so closing and reopening
Sky View or restarting the app does not ask again early; a stored deadline more than 24 h ahead is cut to 24 h.
other failures back off from 15 s to 5 min. Between polls, positions move along their track at ground speed for at
most 30 s, then show dimmed where last heard and disappear at 60 s.

## Geometry

WGS84 geodetic to ECEF to local east/north/up at the cell centre (height 0), then the existing stereographic
projection. Uses GNSS altitude when reported, else pressure altitude. Checked against pymap3d's `geodetic2aer`
(independent) on nine cases to 1e-6° (`test/features/sky_view/fixtures/make_geodesy_reference.py`).

The observer is the cell centre, up to about 8 km from the phone, so a nearby plane can be drawn tens of degrees from
where it is; one 60 km away, a few degrees. The panel and the details say positions are approximate.
