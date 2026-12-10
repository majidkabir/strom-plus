"""Sets up a fresh Home Assistant for the Smart home check: owner account, a non-admin family member, and
(optionally) the Energi Data Service add-on configured for Radius. Prints KEY=value lines for $GITHUB_ENV."""
import json
import os
import sys
import time
import urllib.parse
import urllib.request

import websocket  # pip install websocket-client

HA = os.environ.get("HA_URL", "http://localhost:8123")
CLIENT = HA + "/"


def req(method, path, body=None, token=None, form=False):
    data = None
    headers = {}
    if body is not None:
        if form:
            data = urllib.parse.urlencode(body).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        else:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = "Bearer " + token
    r = urllib.request.Request(HA + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(r, timeout=60) as resp:
            text = resp.read().decode()
            return resp.status, (json.loads(text) if text.strip().startswith(("{", "[")) else text)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def log(*a):
    print(*a, file=sys.stderr)


def token_for(code):
    _, t = req("POST", "/auth/token", {"grant_type": "authorization_code", "code": code, "client_id": CLIENT}, form=True)
    return t["access_token"]


def ws(token, messages):
    """Sends websocket commands in order, returns their results."""
    url = HA.replace("http", "ws") + "/api/websocket"
    w = websocket.create_connection(url, timeout=60)
    w.recv()
    w.send(json.dumps({"type": "auth", "access_token": token}))
    assert json.loads(w.recv())["type"] == "auth_ok"
    out = []
    for i, m in enumerate(messages, start=1):
        m = dict(m, id=i)
        w.send(json.dumps(m))
        while True:
            r = json.loads(w.recv())
            if r.get("id") == i and r.get("type") == "result":
                out.append(r)
                break
    w.close()
    return out


def options(f):
    """A form field's choices as (value, label) pairs, whether given as vol.In or as a select selector."""
    raw = f.get("options") or ((f.get("selector") or {}).get("select") or {}).get("options") or []
    out = []
    for o in raw:
        if isinstance(o, dict):
            out.append((o.get("value"), o.get("label", o.get("value"))))
        elif isinstance(o, (list, tuple)):
            out.append((o[0], o[1] if len(o) > 1 else o[0]))
        else:
            out.append((o, o))
    return out


def fill(schema, wanted):
    """Answers a config flow form: wanted values by field name, else the field's default, else the first option."""
    out = {}
    for f in schema:
        name = f["name"]
        if name in wanted:
            v = wanted[name]
            if callable(v):
                v = v(f)
            if not callable(wanted[name]) and options(f) and v not in [o[0] for o in options(f)]:
                v = pick(str(v))(f)
            out[name] = v
        elif "default" in f:
            out[name] = f["default"]
        elif options(f):
            out[name] = options(f)[0][0]
    return out


def pick(word):
    def choose(f):
        for value, label in options(f):
            if word.lower() in str(label).lower() or word.lower() in str(value).lower():
                return value
        raise SystemExit(f"no option with {word} in {f}")
    return choose


def main():
    for _ in range(180):
        try:
            if req("GET", "/api/onboarding")[0] == 200:
                break
        except Exception:
            pass
        time.sleep(2)
    _, r = req("POST", "/api/onboarding/users", {"client_id": CLIENT, "name": "Test", "username": "test", "password": "test-pass-123", "language": "en"})
    token = token_for(r["auth_code"])
    for step in ("core_config", "analytics"):
        req("POST", f"/api/onboarding/{step}", {}, token)
    req("POST", "/api/onboarding/integration", {"client_id": CLIENT, "redirect_uri": CLIENT + "?auth_callback=1"}, token)
    status, cfg = req("GET", "/api/config", token=token)
    log("HA", cfg.get("version"), cfg.get("time_zone"))
    print(f"HA_VERSION={cfg.get('version')}")
    print("HA_USER=test")
    print("HA_PASS=test-pass-123")

    # A family member who is not an administrator.
    res = ws(token, [{"type": "config/auth/create", "name": "Family", "group_ids": ["system-users"], "local_only": False}])
    user_id = res[0]["result"]["user"]["id"]
    res = ws(token, [{"type": "config/auth_provider/homeassistant/create", "user_id": user_id, "username": "family", "password": "family-pass-123"}])
    log("non-admin user:", res[0].get("success"), res[0].get("error"))
    print("HA_USER2=family")
    print("HA_PASS2=family-pass-123")

    # A house meter (cumulative kWh) with readings today, and a power sensor, as an energy integration makes them.
    energy = {"unit_of_measurement": "kWh", "device_class": "energy", "state_class": "total_increasing", "friendly_name": "House energy"}
    for i in range(5):
        req("POST", "/api/states/sensor.house_energy", {"state": str(5000 + i * 0.25), "attributes": energy}, token)
        time.sleep(1.5)
    req("POST", "/api/states/sensor.house_power", {"state": "1500", "attributes": {"unit_of_measurement": "W", "device_class": "power", "friendly_name": "House power"}}, token)
    time.sleep(3)

    if os.environ.get("EDS") == "1":
        template = os.environ.get("EDS_TEMPLATE", "{{ 0.0396 }}")
        status, flow = req("POST", "/api/config/config_entries/flow", {"handler": "energidataservice", "show_advanced_options": False}, token)
        wanted = {
            "name": "Energi Data Service",
            "country": pick("Denmark"),
            "area": pick("East"),
            "vat": True,
            "in_cent": False,
            "resolution": False,
            "decimals": 4,
            "pricetype": "kWh",
            "cost_template": template,
            "enable_forecast": False,
            "enable_tariffs": True,
            "tariff_charge_owner": pick("Radius"),
        }
        for _ in range(8):
            if not isinstance(flow, dict) or flow.get("type") != "form":
                break
            answer = fill(flow.get("data_schema", []), wanted)
            log("EDS step", flow.get("step_id"), answer)
            status, flow = req("POST", f"/api/config/config_entries/flow/{flow['flow_id']}", answer, token)
        ok = isinstance(flow, dict) and flow.get("type") == "create_entry"
        log("EDS:", status, json.dumps(flow)[:400])
        print(f"EDS_OK={'1' if ok else '0'}")


main()
