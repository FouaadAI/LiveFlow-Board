#!/usr/bin/env python3
"""Build the bundled offline city directory (Phase 4, prayer location).

Source: GeoNames `cities15000` dump (all places with a population of
at least 15,000 or a seat of an administrative division) plus
`countryInfo.txt` for the country names. GeoNames data is CC BY 4.0
(https://www.geonames.org/); attribution also lives in
docs/licenses_and_sources.md and in the JSON's own meta block.

Output: app/assets/data/cities.json with the shape

    {"meta": {...}, "countries": {"DE": "Germany", ...},
     "cities": [[name, countryCode, lat, lon, population, norm], ...]}

`norm` is the search key: NFKD-folded, diacritic-stripped, lowercased
city name, computed HERE so the Dart side compares plain strings (the
same fold runs on the query). Rows are sorted by population desc so a
prefix scan naturally surfaces the larger city first.

Usage:
    python3 build_cities_db.py <cities15000.txt> <countryInfo.txt>
        [--out app/assets/data/cities.json]

The tool is a build-time generator only; the app never touches the
network for the city search (the excerpt ships inside the APK).
"""

from __future__ import annotations

import argparse
import json
import sys
import unicodedata
from pathlib import Path


def fold(text: str) -> str:
    """NFKD-fold + strip combining marks + lowercase (query parity)."""
    decomposed = unicodedata.normalize("NFKD", text)
    stripped = "".join(c for c in decomposed if not unicodedata.combining(c))
    # Letters NFKD does not decompose.
    stripped = (
        stripped.replace("ß", "ss")
        .replace("æ", "ae")
        .replace("œ", "oe")
        .replace("ø", "o")
        .replace("đ", "d")
        .replace("ł", "l")
        .replace("þ", "th")
        .replace("ð", "d")
    )
    return " ".join(stripped.lower().split())


def read_countries(path: Path) -> dict[str, str]:
    countries: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) > 4 and parts[0] and parts[4]:
            countries[parts[0]] = parts[4]
    return countries


def read_cities(path: Path) -> list[list]:
    rows: list[list] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        parts = line.split("\t")
        if len(parts) < 15:
            continue
        name = parts[1].strip()
        country = parts[8].strip()
        try:
            lat = round(float(parts[4]), 4)
            lon = round(float(parts[5]), 4)
            population = int(parts[14])
        except ValueError:
            continue
        if not name or not country:
            continue
        rows.append([name, country, lat, lon, population, fold(name)])
    rows.sort(key=lambda r: -r[4])
    return rows


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cities_txt")
    parser.add_argument("country_info_txt")
    parser.add_argument(
        "--out",
        default=str(
            Path(__file__).resolve().parents[2]
            / "app"
            / "assets"
            / "data"
            / "cities.json"
        ),
    )
    args = parser.parse_args()

    countries_all = read_countries(Path(args.country_info_txt))
    cities = read_cities(Path(args.cities_txt))
    used_codes = sorted({row[1] for row in cities})
    countries = {code: countries_all[code] for code in used_codes if code in countries_all}
    missing = [code for code in used_codes if code not in countries]
    if missing:
        print(f"WARNING: no country name for codes: {missing}", file=sys.stderr)

    payload = {
        "meta": {
            "source": "GeoNames cities15000 dump (places with population >= 15000 or administrative seats)",
            "license": "CC BY 4.0 (https://www.geonames.org/)",
            "excerpt": "name, country, latitude, longitude, population; search key pre-folded",
        },
        "countries": countries,
        "cities": cities,
    }
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(
        json.dumps(payload, ensure_ascii=False, separators=(",", ":")),
        encoding="utf-8",
    )
    print(
        f"cities.json: {len(cities)} cities, {len(countries)} countries, "
        f"{out.stat().st_size} bytes -> {out}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
