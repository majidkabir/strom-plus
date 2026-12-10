"""Browses the network the way the app's Discovery does and prints what it would offer (REPORT lines)."""
import time

from zeroconf import ServiceBrowser, ServiceListener, Zeroconf


class Collect(ServiceListener):
    def __init__(self):
        self.found = {}

    def add_service(self, zc, type_, name):
        self.found[name] = type_

    def update_service(self, zc, type_, name):
        self.found[name] = type_

    def remove_service(self, zc, type_, name):
        pass


zc = Zeroconf()
c = Collect()
ServiceBrowser(zc, ["_home-assistant._tcp.local.", "_http._tcp.local."], c)
time.sleep(12)
seen = 0
for name, type_ in sorted(c.found.items()):
    ha = type_.startswith("_home-assistant")
    if not ha and not name.lower().startswith("evcc"):
        continue
    info = zc.get_service_info(type_, name, timeout=5000)
    if info is None:
        print(f"REPORT mDNS {name}: no details")
        continue
    txt = {k.decode(): (v.decode() if v else None) for k, v in info.properties.items()}
    own = txt.get("internal_url") or txt.get("base_url")
    host = info.parsed_addresses()[0] if info.parsed_addresses() else None
    # The app uses the announced address when there is one, else host:port.
    address = own or (f"http://{host}:{info.port}" if host else None)
    print(f"REPORT mDNS {'Home Assistant' if ha else 'evcc'}: '{txt.get('location_name') or name}' → {address} (txt keys {sorted(txt)})")
    seen += 1
zc.close()
if seen == 0:
    print("REPORT mDNS: nothing found")
