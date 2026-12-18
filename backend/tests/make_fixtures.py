#!/usr/bin/env python3
"""Generate the synthetic relay feeds in fixtures/ (deterministic; documentation IPs only)."""
import base64
import hashlib
import json
import os

# (cc, country, city code, city, relay count)
PLACES = [
    ("se", "Sweden", "sto", "Stockholm", 14),
    ("se", "Sweden", "got", "Gothenburg", 6),
    ("nl", "Netherlands", "ams", "Amsterdam", 16),
    ("nl", "Netherlands", "rtm", "Rotterdam", 4),
    ("ie", "Ireland", "dub", "Dublin", 20),
]


def key(host):
    return base64.b64encode(hashlib.sha256(host.encode()).digest()).decode()


def main():
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
    locations, v2, www = {}, [], []
    n = 0
    for cc, country, cc3, city, count in PLACES:
        locations["%s-%s" % (cc, cc3)] = {"country": country, "city": city,
                                          "latitude": 0.0, "longitude": 0.0}
        for i in range(1, count + 1):
            n += 1
            host = "%s-%s-wg-%03d" % (cc, cc3, i)
            active = i % 7 != 0          # every 7th relay is inactive
            ip = "185.65.134.%d" % n  # a global address, as the helper requires
            v2.append({"hostname": host, "location": "%s-%s" % (cc, cc3), "active": active,
                       "owned": i % 3 == 0, "provider": "Example Hosting %d" % (i % 2),
                       "ipv4_addr_in": ip, "ipv6_addr_in": "2001:db8::%x" % n,
                       "include_in_country": True, "weight": 50 + 10 * (i % 5),
                       "public_key": key(host)})
            www.append({"hostname": host, "country_code": cc, "country_name": country,
                        "city_code": cc3, "city_name": city, "active": active,
                        "multihop_port": 3000 + n if i % 4 else 0, "daita": i % 2 == 0})
    doc = {"locations": locations,
           "wireguard": {"relays": v2, "ipv4_gateway": "10.64.0.1", "ipv6_gateway": "fc00:bbbb:bbbb:bb01::1",
                         "port_ranges": [[53, 53]]}}
    with open(os.path.join(here, "v2.json"), "w") as fh:
        json.dump(doc, fh, indent=1, sort_keys=True)
        fh.write("\n")
    with open(os.path.join(here, "www.json"), "w") as fh:
        json.dump(www, fh, indent=1, sort_keys=True)
        fh.write("\n")
    print(n, "relays")


if __name__ == "__main__":
    main()
