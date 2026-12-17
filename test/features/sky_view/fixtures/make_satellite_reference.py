"""Independent satellite az/el references for the satellite layer.

Skyfield (MIT) propagates with the python sgp4 package (MIT, Vallado's code)
and converts TEME to ITRS on its own, so the Dart layer is checked against an
implementation it does not share code with. Uses Skyfield's built-in
timescale, so nothing is downloaded. Regenerate with:
  python3 -m venv venv && venv/bin/pip install skyfield==1.53
  venv/bin/python -I make_satellite_reference.py > satellite_reference.json
"""
import json
import pathlib

from skyfield.api import EarthSatellite, load, wgs84

here = pathlib.Path(__file__).parent
ts = load.timescale(builtin=True)

lines = (here / "celestrak_stations_sample.tle").read_text().splitlines()
lines += (here / "celestrak_visual_sample.tle").read_text().splitlines()
sats = {}
for i in range(0, len(lines) - 2, 3):
    name, l1, l2 = lines[i].strip(), lines[i + 1], lines[i + 2]
    sats[l1[2:7].strip()] = (name, l1, l2)

OBSERVERS = [(37.8, -122.4), (-33.9, 151.2), (51.5, -0.1), (64.8, -147.7)]
NORAD = ["25544", "48274", "20580", "25994"]  # ISS, Tiangong, Hubble, Terra
TIMES = [(2026, 12, 10, 0, 0, 0), (2026, 12, 10, 6, 17, 30), (2026, 12, 11, 19, 3, 0)]

cases = []
for norad in NORAD:
    if norad not in sats:
        continue
    name, l1, l2 = sats[norad]
    sat = EarthSatellite(l1, l2, name, ts)
    for lat, lon in OBSERVERS:
        site = wgs84.latlon(lat, lon, 0)
        for t in TIMES:
            when = ts.utc(*t)
            alt, az, dist = (sat - site).at(when).altaz()
            cases.append({
                "norad": norad,
                "observer": [lat, lon],
                "utc": "%04d-%02d-%02dT%02d:%02d:%02dZ" % t,
                "azimuth": round(az.degrees, 6),
                "elevation": round(alt.degrees, 6),
                "range_km": round(dist.km, 4),
            })
# Plus each culmination of the ISS over the first observer in two days: high
# in the sky, where a sign or frame error shows most.
name, l1, l2 = sats["25544"]
iss = EarthSatellite(l1, l2, name, ts)
site = wgs84.latlon(37.8, -122.4, 0)
times, events = iss.find_events(site, ts.utc(2026, 12, 10), ts.utc(2026, 12, 12), altitude_degrees=10)
for t, e in zip(times, events):
    if e != 1:
        continue
    # Whole seconds, so the Dart side asks for exactly the same instant.
    y, mo, d, h, mi, sec = t.utc
    t = ts.utc(y, mo, d, h, mi, int(sec))
    alt, az, dist = (iss - site).at(t).altaz()
    cases.append({
        "norad": "25544",
        "observer": [37.8, -122.4],
        "utc": "%04d-%02d-%02dT%02d:%02d:%02dZ" % (y, mo, d, h, mi, int(sec)),
        "azimuth": round(az.degrees, 6),
        "elevation": round(alt.degrees, 6),
        "range_km": round(dist.km, 4),
    })
print(json.dumps({"source": "skyfield 1.53 EarthSatellite altaz, builtin timescale", "cases": cases}, indent=1))
