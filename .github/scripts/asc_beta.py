"""TestFlight through the App Store Connect API.

  asc_beta.py status   → the newest builds: number, processing, beta review state and groups
  asc_beta.py submit   → the newest processed build: export compliance, "What to test", into the
                         external group, and submitted for Beta App Review

Reads ASC_KEY_ID, ASC_ISSUER_ID, the key at $RUNNER_TEMP/AuthKey.p8, BUNDLE_ID, GROUP and WHATS_NEW.
Prints ::notice:: / ::error:: lines, so the result shows as annotations on the run.
"""
import json
import os
import sys
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(__file__))
from asc_certs import API, token  # noqa: E402


def call(method, path, body=None):
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        try:
            errs = json.loads(detail).get("errors", [])
            detail = "; ".join(f"{x.get('title')}: {x.get('detail')}" for x in errs) or detail
        except ValueError:
            pass
        raise RuntimeError(f"{method} {path} → {e.code} {detail}") from None


def note(text):
    print("::notice::" + text.replace("\n", " "))


def builds(app):
    data, inc = [], {}
    url = f"/builds?filter[app]={app}&limit=200&include=betaAppReviewSubmission,betaGroups,preReleaseVersion"
    while url:
        page = call("GET", url)
        data += page["data"]
        inc.update({(i["type"], i["id"]): i for i in page.get("included", [])})
        url = page.get("links", {}).get("next")
    # Newest first, by build number (the API's own order isn't reliable here).
    data.sort(key=lambda b: int(b["attributes"]["version"]) if b["attributes"]["version"].isdigit() else 0, reverse=True)
    out = []
    for b in data[:6]:
        rel = b["relationships"]
        sub = rel.get("betaAppReviewSubmission", {}).get("data")
        review = inc.get(("betaAppReviewSubmissions", sub["id"]), {}).get("attributes", {}).get("betaReviewState") if sub else None
        groups = [inc.get(("betaGroups", g["id"]), {}).get("attributes", {}).get("name", g["id"])
                  for g in rel.get("betaGroups", {}).get("data", [])]
        pre = rel.get("preReleaseVersion", {}).get("data")
        version = inc.get(("preReleaseVersions", pre["id"]), {}).get("attributes", {}).get("version") if pre else "?"
        out.append({"id": b["id"], "number": b["attributes"]["version"], "version": version,
                    "state": b["attributes"]["processingState"], "expired": b["attributes"].get("expired"),
                    "encryption": b["attributes"].get("usesNonExemptEncryption"), "review": review, "groups": groups})
    return out


def main():
    bundle = os.environ.get("BUNDLE_ID", "com.majidkabir.stromplus")
    apps = call("GET", f"/apps?filter[bundleId]={bundle}")["data"]
    if not apps:
        print(f"::error::No app with bundle id {bundle}")
        sys.exit(1)
    app = apps[0]["id"]
    rows = builds(app)
    for b in rows:
        note(f"Build {b['version']} ({b['number']}): {b['state']}, review {b['review'] or 'not submitted'}, "
             f"groups {', '.join(b['groups']) or 'none'}")
    if sys.argv[1] != "submit":
        return

    name = os.environ.get("GROUP", "Public")
    groups = call("GET", f"/apps/{app}/betaGroups?limit=50")["data"]
    group = next((g for g in groups if g["attributes"]["name"] == name), None)
    if not group:
        print(f"::error::No TestFlight group named {name}")
        sys.exit(1)

    build = next((b for b in rows if b["state"] == "VALID" and not b["expired"]), None)
    if not build:
        print("::error::No processed build yet")
        sys.exit(1)
    waiting = [b for b in rows if b["review"] in ("WAITING_FOR_REVIEW", "IN_REVIEW") and b["id"] != build["id"]]

    if build["encryption"] is None:
        call("PATCH", f"/builds/{build['id']}", {"data": {"type": "builds", "id": build["id"],
                                                         "attributes": {"usesNonExemptEncryption": False}}})
        note(f"Build {build['number']}: export compliance set (no non-exempt encryption)")

    whats_new = os.environ.get("WHATS_NEW", "").strip()
    if whats_new:
        locs = call("GET", f"/builds/{build['id']}/betaBuildLocalizations")["data"]
        en = next((l for l in locs if l["attributes"]["locale"].startswith("en")), None)
        if en:
            call("PATCH", f"/betaBuildLocalizations/{en['id']}",
                 {"data": {"type": "betaBuildLocalizations", "id": en["id"], "attributes": {"whatsNew": whats_new}}})
        else:
            call("POST", "/betaBuildLocalizations",
                 {"data": {"type": "betaBuildLocalizations", "attributes": {"locale": "en-US", "whatsNew": whats_new},
                           "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}})
        note(f"Build {build['number']}: What to test set")

    if name not in build["groups"]:
        call("POST", f"/betaGroups/{group['id']}/relationships/builds", {"data": [{"type": "builds", "id": build["id"]}]})
        note(f"Build {build['number']} added to {name}")

    if build["review"]:
        note(f"Build {build['number']} is already submitted: {build['review']}")
        return
    if waiting:
        w = waiting[0]
        print(f"::error::Build {w['number']} is still {w['review']}; Apple reviews one build at a time. "
              f"Build {build['number']} is in {name} and goes to review once that one is done.")
        sys.exit(1)
    try:
        call("POST", "/betaAppReviewSubmissions",
             {"data": {"type": "betaAppReviewSubmissions",
                       "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}})
        note(f"Build {build['number']} submitted for Beta App Review")
    except RuntimeError as e:
        print(f"::error::{e}")
        sys.exit(1)


if __name__ == "__main__":
    main()
