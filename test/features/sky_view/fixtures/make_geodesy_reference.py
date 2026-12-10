"""Independent az/el/range references for sky_geodesy.dart.

Uses pymap3d (an independent WGS84 implementation, BSD-2-Clause) so the Dart
code is checked against something it was not derived from. Regenerate with:
  python3 -m venv venv && venv/bin/pip install pymap3d==3.1.0
  venv/bin/python -I make_geodesy_reference.py > geodesy_reference.json
"""
import json

import pymap3d

# observer lat, lon, h (m); target lat, lon, h (m)
CASES = [
    ("overhead", (37.8, -122.4, 0), (37.8, -122.4, 10000)),
    ("east 20 km FL350", (37.8, -122.4, 0), (37.8, -122.173, 10668)),
    ("north 50 km", (51.5, -0.1, 0), (51.95, -0.1, 11000)),
    ("south hemisphere", (-33.9, 151.2, 0), (-34.2, 150.9, 9000)),
    ("antimeridian", (-16.7, -179.9, 0), (-16.6, 179.8, 7000)),
    ("far low, below horizon", (40.0, -75.0, 0), (42.5, -72.0, 3000)),
    ("high latitude", (69.6, 18.9, 0), (69.9, 19.5, 11500)),
    ("observer raised", (39.7, -105.0, 1600), (39.9, -104.7, 4000)),
    ("equator west", (0.0, -78.5, 2800), (0.3, -78.9, 10000)),
]

out = []
for name, (olat, olon, oh), (tlat, tlon, th) in CASES:
    az, el, rng = pymap3d.geodetic2aer(tlat, tlon, th, olat, olon, oh)
    out.append({
        "name": name,
        "observer": [olat, olon, oh],
        "target": [tlat, tlon, th],
        "azimuth": round(float(az), 6),
        "elevation": round(float(el), 6),
        "range": round(float(rng), 3),
    })
print(json.dumps({"source": "pymap3d 3.1.0 geodetic2aer (WGS84)", "cases": out}, indent=1))
