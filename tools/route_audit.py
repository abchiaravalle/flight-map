#!/usr/bin/env python3
"""route_audit.py collect <out.json>: sample live airline flights (adsb.fi, 1 req/s) around busy areas, look up each
callsign's published route (adsbdb), and save plane + route. GET only, public APIs, polite spacing."""
import json, sys, time, urllib.request, urllib.error, os, re

UA = "FlightMap/0.4 (+https://github.com/abchiaravalle/flight-map)"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
AIRLINES = {r[0] for r in json.load(open(os.path.join(ROOT, "Sources/Resources/airlines.json")))["rows"]}

def get(url, timeout=15):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.load(r), dict(r.headers)
    except urllib.error.HTTPError as e:
        try: body = json.load(e)
        except Exception: body = None
        return e.code, body, dict(e.headers or {})

AREAS = [("Atlanta", 33.7, -84.4), ("Chicago", 41.9, -87.8), ("Dallas", 32.9, -97.0),
         ("Los Angeles", 34.0, -118.3), ("London", 51.5, -0.5)]

def collect(out, per_area=13):
    flights = []
    for name, lat, lon in AREAS:
        st, d, _ = get(f"https://opendata.adsb.fi/api/v3/lat/{lat}/lon/{lon}/dist/200")
        time.sleep(1.2)
        if st != 200: print(name, "adsb.fi", st); continue
        picks = []
        for a in d.get("ac", []):
            cs = (a.get("flight") or "").strip()
            if not re.fullmatch(r"[A-Z]{3}\d[0-9A-Z]{0,3}", cs) or cs[:3] not in AIRLINES: continue
            if a.get("alt_baro") == "ground" or not isinstance(a.get("alt_baro"), int) or a["alt_baro"] < 8000: continue
            if (a.get("dbFlags") or 0) & 12: continue
            if "lat" not in a or "track" not in a: continue
            picks.append(a)
        picks.sort(key=lambda a: a["hex"])
        for a in picks[:per_area]:
            cs = a["flight"].strip()
            st, r, _ = get(f"https://api.adsbdb.com/v0/callsign/{cs}")
            time.sleep(0.4)
            fr = (r or {}).get("response", {}).get("flightroute") if isinstance((r or {}).get("response"), dict) else None
            route = None
            if fr:
                route = {k: {"icao": fr[k]["icao_code"], "iata": fr[k]["iata_code"], "lat": fr[k]["latitude"], "lon": fr[k]["longitude"]}
                         for k in ("origin", "destination")}
                if fr.get("midpoint"): route["midpoint"] = {"icao": fr["midpoint"]["icao_code"]}
            flights.append({"area": name, "hex": a["hex"], "callsign": cs, "reg": a.get("r"), "type": a.get("t"),
                            "lat": a["lat"], "lon": a["lon"], "track": a["track"], "alt": a["alt_baro"], "gs": a.get("gs"),
                            "route": route})
        print(f"{name}: {min(per_area, len(picks))} flights")
    json.dump(flights, open(out, "w"), indent=1)
    print("saved", len(flights), "flights,", sum(1 for f in flights if f["route"]), "with a published route")

if __name__ == "__main__":
    if sys.argv[1] == "collect": collect(sys.argv[2])
