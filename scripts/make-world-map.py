#!/usr/bin/env python3
"""Makes the country outlines the visitor map draws: Sources/UjelangCore/Resources/world-110m.json.

    python3 -I scripts/make-world-map.py <ne_110m_admin_0_countries.geojson> [output.json]

The input is Natural Earth's "Admin 0 - Countries" at 1:110m as GeoJSON (public domain,
https://www.naturalearthdata.com; the file geojson/ne_110m_admin_0_countries.geojson of
https://github.com/nvkelso/natural-earth-vector). It is downloaded once by the developer and is not part of the
repository; the app never fetches it. Standard library only; the input is read as JSON and nothing else.

Output: [{"c":"ch","r":[[[lon,lat],...],...]},...], sorted by code, one entry per country.
- "c" is the lower-case ISO 3166-1 alpha-2 code (ISO_A2_EH, else ISO_A2), as Matomo names countries. A territory
  without one (Northern Cyprus, Somaliland) has "": it is drawn as land and never shaded.
- "r" holds the rings of the country's polygons, outer rings and holes alike (South Africa has one, around Lesotho):
  filled by the even-odd rule, a hole stays open. A ring's last point is not repeated: it closes at its first.
- Coordinates are rounded to two decimals; points that fall together are dropped, and so are rings that are no
  longer an area. Antarctica is left out.
"""

import hashlib
import json
import os
import re
import sys

DEFAULT_OUTPUT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "Sources", "UjelangCore", "Resources", "world-110m.json",
)
MAX_BYTES = 150_000
CODE = re.compile(r"^[A-Z]{2}$")


def country_code(properties):
    for key in ("ISO_A2_EH", "ISO_A2"):
        value = str(properties.get(key) or "").strip().upper()
        if CODE.match(value):
            return value.lower()
    return ""


def ring_points(ring):
    points = []
    for position in ring:
        point = [round(float(position[0]), 2), round(float(position[1]), 2)]
        if not points or points[-1] != point:
            points.append(point)
    if len(points) > 1 and points[0] == points[-1]:
        points.pop()
    return points


def has_area(points):
    if len(points) < 3:
        return False
    doubled = 0.0
    for index, (x1, y1) in enumerate(points):
        x2, y2 = points[(index + 1) % len(points)]
        doubled += x1 * y2 - x2 * y1
    return abs(doubled) > 0


def all_rings(geometry):
    kind = geometry.get("type")
    if kind == "Polygon":
        polygons = [geometry["coordinates"]]
    elif kind == "MultiPolygon":
        polygons = geometry["coordinates"]
    else:
        return []
    rings = [ring_points(ring) for polygon in polygons for ring in polygon]
    return [ring for ring in rings if has_area(ring)]


def number(value):
    """-12.5 and 7 instead of -12.50 and 7.0."""
    text = f"{value:.2f}".rstrip("0").rstrip(".")
    return "0" if text in ("-0", "") else text


def encode(countries):
    parts = []
    for code, rings in countries:
        encoded = ",".join(
            "[" + ",".join(f"[{number(lon)},{number(lat)}]" for lon, lat in ring) + "]" for ring in rings
        )
        parts.append('{"c":' + json.dumps(code) + ',"r":[' + encoded + "]}")
    return "[" + ",\n".join(parts) + "]\n"


def main(arguments):
    if len(arguments) not in (2, 3):
        print(__doc__, file=sys.stderr)
        return 2
    source = arguments[1]
    output = arguments[2] if len(arguments) == 3 else DEFAULT_OUTPUT
    with open(source, "rb") as file:
        raw = file.read()
    collection = json.loads(raw)
    if collection.get("type") != "FeatureCollection":
        print("Not a GeoJSON FeatureCollection.", file=sys.stderr)
        return 1

    by_code = {}
    uncoded = []
    for feature in collection["features"]:
        properties = feature.get("properties") or {}
        if properties.get("ADM0_A3") == "ATA" or properties.get("ISO_A2") == "AQ":
            continue
        rings = all_rings(feature.get("geometry") or {})
        if not rings:
            continue
        code = country_code(properties)
        if code:
            by_code.setdefault(code, []).extend(rings)
        else:
            uncoded.append((str(properties.get("NAME") or ""), rings))

    countries = sorted(by_code.items()) + [("", rings) for _, rings in sorted(uncoded)]
    text = encode(countries)
    data = text.encode("ascii")
    if len(data) > MAX_BYTES:
        print(f"{len(data)} bytes: more than {MAX_BYTES}.", file=sys.stderr)
        return 1
    with open(output, "wb") as file:
        file.write(data)

    points = sum(len(ring) for _, rings in countries for ring in rings)
    print(f"source sha256 {hashlib.sha256(raw).hexdigest()}")
    print(f"{len(by_code)} countries with a code, {len(uncoded)} without: {', '.join(name for name, _ in sorted(uncoded))}")
    print(f"{sum(len(rings) for _, rings in countries)} rings, {points} points, {len(data)} bytes -> {output}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
