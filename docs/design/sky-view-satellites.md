# Sky View: satellites

Second live layer on the Sky View map, after aircraft. Off by default, with its own switch (satellite icon in the app
bar, stored as `sky_view.satellites`) and its own one-time notice (`sky_view.satellite_notice_v1`). A stored "on"
without the accepted notice stays off.

## Source

CelesTrak GP element sets, `GROUP=stations` and `GROUP=visual`, `FORMAT=TLE`, fetched from the phone with a dedicated
Dio (no interceptors, no redirects). The request names a group, never a location, and carries no credentials. Credit:
"Orbital data: CelesTrak (celestrak.org)."

CelesTrak's usage policy asks for one download per 2-hour update and for clients to stop after errors. The phone
follows it:

- Each group's text and its own fetch time are stored on the phone as soon as that group arrives. A group younger
  than 2 h is used as is, across map visits and app restarts, so each group is asked for at most once per 2 h. A
  refresh that stops part way (an error, or the map closing) keeps the groups that arrived; the next one asks only for
  the rest. A clock set back (negative age) refetches.
- If phone storage cannot be opened or written, the app keeps a memory copy of the same cache and waits, so the
  limits still hold until the app is closed.
- 500 or 503, or a network failure, waits 15 min; any other non-200, or a body with no valid element sets, waits 2 h.
  The wait is stored too, so reopening the map does not retry early. A stored wait more than 2 h ahead (clock set
  back) is cut to 2 h.
- While the layer is on and the map is showing, a local check runs every 10 min; it downloads only when the cache is
  due. Nothing runs while the app is in the background or another page, dialog or sheet covers the map.

## Positions

SGP4 by `satellite_observer` 1.0.1 (pure Dart, MIT, pinned), observed from the 0.1° cell. At 400 km or more, the cell's
few km move a satellite by well under a degree. Element sets more than 30 days from now are skipped. Up to 60 above
the horizon are drawn, highest first, dimmed when in Earth's shadow. Tapping one shows its name, NORAD number,
az/el/range, sunlight, orbit-data age and, for the ISS, the next pass above 10° within two days.

Checked against Skyfield 1.53 (python `sgp4`, independent TEME to ITRS) for 4 satellites, 4 observers and 3 times;
the generator is `test/features/sky_view/fixtures/make_satellite_reference.py`. The ISS culmination time is checked
against Skyfield too.

## Screenshots

`docs/screenshots/sky-view/satellites-phone-390.png`, `satellites-desktop-1280.png`, `satellites-notice-phone-390.png`
(regenerate with `flutter test --update-goldens --dart-define=SKY_SCREENSHOTS=true
test/features/sky_view/sky_view_screenshots_test.dart`).
