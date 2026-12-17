"""App Store listing through the App Store Connect API.

  asc_store.py status       → writes store-out/status.json: app, app info, localizations, versions, availability
  asc_store.py apply        → applies store/ (texts per locale, category, age rating, review details,
                              price free, Denmark only) to the app and its 1.0 version, attaches the newest build
  asc_store.py screenshots  → replaces the version's iPhone 6.9" screenshots with store/<locale>/screenshots/*.png
  asc_store.py previews     → replaces the version's iPhone 6.9" app previews with store/<locale>/previews/*.mp4
  asc_store.py event        → creates or updates the In-App Event in store/$EVENT/ (default store/event/: texts, schedule, art)
  asc_store.py submitevents → sends events that are ready to App Review on their own
  asc_store.py nominate     → sends the featuring nomination in store/nomination.json (once per name)
  asc_store.py accessibility → publishes the Accessibility Nutrition Label in store/accessibility.json
  asc_store.py cpp          → creates or updates the custom product pages in store/cpp/<page>/
  asc_store.py cancel       → takes back the open review submission
  asc_store.py submit       → submits the version for App Review, with the event and custom product pages that are ready
"""
import hashlib
import json
import os
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(__file__))
from asc_beta import call  # noqa: E402

BUNDLE = os.environ.get("BUNDLE_ID", "com.majidkabir.stromplus")
OUT = os.environ.get("OUT", "store-out")
STORE = os.environ.get("STORE", "store")
VERSION = os.environ.get("VERSION", "1.0")
# Availability lives in API v2.
V2 = "https://api.appstoreconnect.apple.com/v2"


def note(t):
    print("::notice::" + t.replace("\n", " "))


def get_all(path):
    out, url = [], path
    while url:
        page = call("GET", url)
        out += page["data"] if isinstance(page["data"], list) else [page["data"]]
        url = page.get("links", {}).get("next")
    return out


def app():
    return call("GET", f"/apps?filter[bundleId]={BUNDLE}")["data"][0]


def read(locale, name):
    p = os.path.join(STORE, locale, name)
    return open(p, encoding="utf-8").read().strip() if os.path.exists(p) else None


def status():
    a = app()
    info = {"app": a["attributes"], "appInfos": [], "versions": []}
    for i in get_all(f"/apps/{a['id']}/appInfos"):
        locs = get_all(f"/appInfos/{i['id']}/appInfoLocalizations")
        info["appInfos"].append({"id": i["id"], "attributes": i["attributes"],
                                 "localizations": [l["attributes"] for l in locs]})
    for v in get_all(f"/apps/{a['id']}/appStoreVersions"):
        locs = get_all(f"/appStoreVersions/{v['id']}/appStoreVersionLocalizations")
        info["versions"].append({"id": v["id"], "attributes": v["attributes"],
                                 "localizations": [l["attributes"] for l in locs]})
    try:
        av = call("GET", f"/apps/{a['id']}/appAvailabilityV2")
        info["availability"] = av["data"]["attributes"]
    except RuntimeError as e:
        info["availability"] = str(e)
    os.makedirs(OUT, exist_ok=True)
    json.dump(info, open(os.path.join(OUT, "status.json"), "w"), indent=2, ensure_ascii=False)
    note(f"App {a['attributes'].get('name')} primary {a['attributes'].get('primaryLocale')}; "
         f"versions {[v['attributes'].get('versionString') + ' ' + v['attributes'].get('appStoreState', '') for v in info['versions']]}")


def locales():
    """Folders that hold a listing (name.txt), not the art and page folders next to them."""
    return sorted(d for d in os.listdir(STORE) if os.path.exists(os.path.join(STORE, d, "name.txt")))


def version(a):
    for v in get_all(f"/apps/{a['id']}/appStoreVersions?filter[platform]=IOS"):
        if v["attributes"]["appStoreState"] in ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED",
                                                "METADATA_REJECTED", "INVALID_BINARY"):
            if v["attributes"]["versionString"] != VERSION:
                call("PATCH", f"/appStoreVersions/{v['id']}", {"data": {"type": "appStoreVersions", "id": v["id"],
                                                                      "attributes": {"versionString": VERSION}}})
            return v
    v = call("POST", "/appStoreVersions", {"data": {"type": "appStoreVersions",
                                                     "attributes": {"platform": "IOS", "versionString": VERSION},
                                                     "relationships": {"app": {"data": {"type": "apps", "id": a["id"]}}}}})["data"]
    note(f"Created version {VERSION}")
    return v


def upsert(kind, parent_kind, parent_id, existing, locale, attrs):
    attrs = {k: v for k, v in attrs.items() if v is not None}
    if not attrs:
        return
    if locale in existing:
        call("PATCH", f"/{kind}/{existing[locale]}", {"data": {"type": kind, "id": existing[locale], "attributes": attrs}})
    else:
        rel = parent_kind[:-1] if parent_kind.endswith("s") else parent_kind
        call("POST", f"/{kind}", {"data": {"type": kind, "attributes": {"locale": locale, **attrs},
                                            "relationships": {rel: {"data": {"type": parent_kind, "id": parent_id}}}}})


def apply():
    a = app()
    cfg = json.load(open(os.path.join(STORE, "app.json"), encoding="utf-8"))
    if cfg.get("primaryLocale") and a["attributes"].get("primaryLocale") != cfg["primaryLocale"]:
        call("PATCH", f"/apps/{a['id']}", {"data": {"type": "apps", "id": a["id"],
                                                   "attributes": {"primaryLocale": cfg["primaryLocale"]}}})
        note(f"Primary language {cfg['primaryLocale']}")
    call("PATCH", f"/apps/{a['id']}", {"data": {"type": "apps", "id": a["id"],
                                               "attributes": {"contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}})

    # The version first: for an app that is live, Apple opens an editable app info only once a new version exists.
    v = version(a)

    # App info: name, subtitle, privacy policy, category, age rating. The live one can't be changed.
    infos = get_all(f"/apps/{a['id']}/appInfos")
    info = next((i for i in infos if i["attributes"].get("appStoreState") not in ("READY_FOR_SALE", "READY_FOR_DISTRIBUTION")), None)
    if info is None:
        note("App info is live and not editable now: left as it is")
    else:
        app_info(info, cfg)
    version_texts(a, v, cfg)


def app_info(info, cfg):
    call("PATCH", f"/appInfos/{info['id']}", {"data": {"type": "appInfos", "id": info["id"], "relationships": {
        "primaryCategory": {"data": {"type": "appCategories", "id": cfg["primaryCategory"]}},
        "secondaryCategory": {"data": {"type": "appCategories", "id": cfg["secondaryCategory"]}}}}})
    existing = {l["attributes"]["locale"]: l["id"] for l in get_all(f"/appInfos/{info['id']}/appInfoLocalizations")}
    for loc in locales():
        upsert("appInfoLocalizations", "appInfos", info["id"], existing, loc,
               {"name": read(loc, "name.txt"), "subtitle": read(loc, "subtitle.txt"),
                "privacyPolicyUrl": read(loc, "privacy_url.txt")})
        note(f"App info {loc}")
    age = call("GET", f"/appInfos/{info['id']}/ageRatingDeclaration")["data"]
    call("PATCH", f"/ageRatingDeclarations/{age['id']}", {"data": {"type": "ageRatingDeclarations", "id": age["id"],
                                                                   "attributes": cfg["ageRating"]}})
    note("Age rating set")


def version_texts(a, v, cfg):
    # The version: texts, review details, build.
    existing = {l["attributes"]["locale"]: l["id"] for l in get_all(f"/appStoreVersions/{v['id']}/appStoreVersionLocalizations")}
    for loc in locales():
        upsert("appStoreVersionLocalizations", "appStoreVersions", v["id"], existing, loc,
               {"description": read(loc, "description.txt"), "keywords": read(loc, "keywords.txt"),
                "promotionalText": read(loc, "promotional_text.txt"), "supportUrl": read(loc, "support_url.txt"),
                "marketingUrl": read(loc, "marketing_url.txt"),
                # A first version has no "What's New".
                "whatsNew": read(loc, "whats_new.txt") if VERSION != "1.0" else None})
        note(f"Version texts {loc}")
    call("PATCH", f"/appStoreVersions/{v['id']}", {"data": {"type": "appStoreVersions", "id": v["id"], "attributes": {
        "copyright": cfg["copyright"], "releaseType": cfg.get("releaseType", "MANUAL")}}})

    # Contact details: the same as TestFlight's (kept in App Store Connect, not in this public repo).
    beta = call("GET", f"/apps/{a['id']}/betaAppReviewDetail")["data"]["attributes"]
    review_attrs = {"contactFirstName": beta.get("contactFirstName"), "contactLastName": beta.get("contactLastName"),
                    "contactEmail": beta.get("contactEmail"), "contactPhone": beta.get("contactPhone"),
                    "demoAccountRequired": False, "notes": read("review", "notes.txt")}
    try:
        d = call("GET", f"/appStoreVersions/{v['id']}/appStoreReviewDetail")["data"]
    except RuntimeError:
        d = None
    if d:
        call("PATCH", f"/appStoreReviewDetails/{d['id']}", {"data": {"type": "appStoreReviewDetails", "id": d["id"], "attributes": review_attrs}})
    else:
        call("POST", "/appStoreReviewDetails", {"data": {"type": "appStoreReviewDetails", "attributes": review_attrs,
                                                          "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": v["id"]}}}}})
    note("Review details set")

    builds = get_all(f"/builds?filter[app]={a['id']}&filter[processingState]=VALID&limit=200")
    builds.sort(key=lambda b: int(b["attributes"]["version"]) if b["attributes"]["version"].isdigit() else 0, reverse=True)
    if builds:
        b = builds[0]
        call("PATCH", f"/appStoreVersions/{v['id']}/relationships/build", {"data": {"type": "builds", "id": b["id"]}})
        note(f"Build {b['attributes']['version']} attached")

    # Free, in Denmark only.
    try:
        free = next(p for p in get_all(f"/apps/{a['id']}/appPricePoints?filter[territory]=DNK&limit=200")
                    if float(p["attributes"]["customerPrice"]) == 0)
        call("POST", "/appPriceSchedules", {"data": {"type": "appPriceSchedules", "relationships": {
            "app": {"data": {"type": "apps", "id": a["id"]}},
            "baseTerritory": {"data": {"type": "territories", "id": "DNK"}},
            "manualPrices": {"data": [{"type": "appPrices", "id": "${price}"}]}}},
            "included": [{"type": "appPrices", "id": "${price}", "attributes": {"startDate": None},
                          "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": free["id"]}}}}]})
        note("Price: free")
    except (RuntimeError, StopIteration) as e:
        print(f"::warning::Price not set: {e}")
    try:
        try:
            av = call("GET", f"/apps/{a['id']}/appAvailabilityV2")["data"]
            # Turn every territory off but Denmark.
            for t in get_all(f"{V2}/appAvailabilities/{av['id']}/territoryAvailabilities?include=territory&limit=200"):
                tid = t["relationships"]["territory"]["data"]["id"]
                on = tid == "DNK"
                if t["attributes"].get("available") != on:
                    call("PATCH", f"/territoryAvailabilities/{t['id']}", {"data": {"type": "territoryAvailabilities", "id": t["id"],
                                                                                  "attributes": {"available": on}}})
        except RuntimeError:
            # Every territory has to be listed: Denmark on, the rest off.
            territories = [t["id"] for t in get_all("/territories?limit=200")]
            refs = [{"type": "territoryAvailabilities", "id": f"${{{t}}}"} for t in territories]
            included = [{"type": "territoryAvailabilities", "id": f"${{{t}}}", "attributes": {"available": t == "DNK"},
                         "relationships": {"territory": {"data": {"type": "territories", "id": t}}}} for t in territories]
            call("POST", f"{V2}/appAvailabilities", {"data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": False},
                "relationships": {"app": {"data": {"type": "apps", "id": a["id"]}},
                                  "territoryAvailabilities": {"data": refs}}},
                "included": included})
        note("Available in Denmark only")
    except RuntimeError as e:
        print(f"::warning::Availability not set: {e}")


def screenshots():
    a = app()
    v = version(a)
    locs = {l["attributes"]["locale"]: l["id"] for l in get_all(f"/appStoreVersions/{v['id']}/appStoreVersionLocalizations")}
    for loc in locales():
        folder = os.path.join(STORE, loc, "screenshots")
        if loc not in locs or not os.path.isdir(folder):
            continue
        files = sorted(f for f in os.listdir(folder) if f.endswith(".png"))
        sets = get_all(f"/appStoreVersionLocalizations/{locs[loc]}/appScreenshotSets")
        s = next((x for x in sets if x["attributes"]["screenshotDisplayType"] == "APP_IPHONE_67"), None)
        if s:
            for shot in get_all(f"/appScreenshotSets/{s['id']}/appScreenshots"):
                call("DELETE", f"/appScreenshots/{shot['id']}")
        else:
            s = call("POST", "/appScreenshotSets", {"data": {"type": "appScreenshotSets",
                                                              "attributes": {"screenshotDisplayType": "APP_IPHONE_67"},
                                                              "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": locs[loc]}}}}})["data"]
        for f in files:
            data = open(os.path.join(folder, f), "rb").read()
            shot = call("POST", "/appScreenshots", {"data": {"type": "appScreenshots", "attributes": {"fileName": f, "fileSize": len(data)},
                                                              "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": s["id"]}}}}})["data"]
            for op in shot["attributes"]["uploadOperations"]:
                chunk = data[op["offset"]:op["offset"] + op["length"]]
                req = urllib.request.Request(op["url"], data=chunk, method=op["method"],
                                             headers={h["name"]: h["value"] for h in op["requestHeaders"]})
                urllib.request.urlopen(req).read()
            call("PATCH", f"/appScreenshots/{shot['id']}", {"data": {"type": "appScreenshots", "id": shot["id"], "attributes": {
                "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
        note(f"{loc}: {len(files)} screenshots")


def previews():
    """App previews: up to three videos per locale, in file name order; the poster frame from a .txt next to each
    (timecode like 00:00:05:00) when there is one."""
    a = app()
    v = version(a)
    locs = {l["attributes"]["locale"]: l["id"] for l in get_all(f"/appStoreVersions/{v['id']}/appStoreVersionLocalizations")}
    for loc in locales():
        folder = os.path.join(STORE, loc, "previews")
        if loc not in locs or not os.path.isdir(folder):
            continue
        files = sorted(f for f in os.listdir(folder) if f.endswith(".mp4"))[:3]
        sets = get_all(f"/appStoreVersionLocalizations/{locs[loc]}/appPreviewSets")
        s = next((x for x in sets if x["attributes"]["previewType"] == "IPHONE_67"), None)
        if s:
            for old in get_all(f"/appPreviewSets/{s['id']}/appPreviews"):
                call("DELETE", f"/appPreviews/{old['id']}")
        else:
            s = call("POST", "/appPreviewSets", {"data": {"type": "appPreviewSets", "attributes": {"previewType": "IPHONE_67"},
                                                           "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": locs[loc]}}}}})["data"]
        for f in files:
            data = open(os.path.join(folder, f), "rb").read()
            attrs = {"fileName": f, "fileSize": len(data), "mimeType": "video/mp4"}
            poster = os.path.join(folder, f[:-4] + ".txt")
            if os.path.exists(poster):
                attrs["previewFrameTimeCode"] = open(poster).read().strip()
            p = call("POST", "/appPreviews", {"data": {"type": "appPreviews", "attributes": attrs,
                                                         "relationships": {"appPreviewSet": {"data": {"type": "appPreviewSets", "id": s["id"]}}}}})["data"]
            for op in p["attributes"]["uploadOperations"]:
                chunk = data[op["offset"]:op["offset"] + op["length"]]
                req = urllib.request.Request(op["url"], data=chunk, method=op["method"],
                                             headers={h["name"]: h["value"] for h in op["requestHeaders"]})
                urllib.request.urlopen(req).read()
            call("PATCH", f"/appPreviews/{p['id']}", {"data": {"type": "appPreviews", "id": p["id"], "attributes": {
                "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
        note(f"{loc}: {len(files)} previews")


def upload(data, ops):
    for op in ops:
        chunk = data[op["offset"]:op["offset"] + op["length"]]
        req = urllib.request.Request(op["url"], data=chunk, method=op["method"],
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        urllib.request.urlopen(req).read()


def rel(kind, id_):
    return {"data": {"type": kind, "id": id_}}


def event():
    """The In-App Event: one per referenceName, editable while a draft (or rejected)."""
    folder = os.path.join(STORE, os.environ.get("EVENT") or "event")
    cfg = json.load(open(os.path.join(folder, "event.json"), encoding="utf-8"))
    a = app()
    sched = [{"territories": cfg["territories"], "publishStart": cfg["publishStart"],
              "eventStart": cfg["eventStart"], "eventEnd": cfg["eventEnd"]}]
    attrs = {k: cfg[k] for k in ("badge", "purchaseRequirement", "primaryLocale", "priority", "purpose", "deepLink") if k in cfg}
    attrs["territorySchedules"] = sched
    ev = next((e for e in get_all(f"/apps/{a['id']}/appEvents") if e["attributes"]["referenceName"] == cfg["referenceName"]), None)
    if ev is None:
        ev = call("POST", "/appEvents", {"data": {"type": "appEvents", "attributes": {"referenceName": cfg["referenceName"], **attrs},
                                                  "relationships": {"app": rel("apps", a["id"])}}})["data"]
    elif ev["attributes"]["eventState"] in ("DRAFT", "READY_FOR_REVIEW", "REJECTED"):
        call("PATCH", f"/appEvents/{ev['id']}", {"data": {"type": "appEvents", "id": ev["id"], "attributes": attrs}})
    else:
        note(f"Event is {ev['attributes']['eventState']}: not changed")
        return
    locs = {l["attributes"]["locale"]: l for l in get_all(f"/appEvents/{ev['id']}/localizations")}
    for loc, texts in cfg["localizations"].items():
        if loc in locs:
            l = locs[loc]
            call("PATCH", f"/appEventLocalizations/{l['id']}", {"data": {"type": "appEventLocalizations", "id": l["id"], "attributes": texts}})
        else:
            l = call("POST", "/appEventLocalizations", {"data": {"type": "appEventLocalizations", "attributes": {"locale": loc, **texts},
                                                                 "relationships": {"appEvent": rel("appEvents", ev["id"])}}})["data"]
        for old in get_all(f"/appEventLocalizations/{l['id']}/appEventScreenshots"):
            call("DELETE", f"/appEventScreenshots/{old['id']}")
        for kind, name in (("EVENT_CARD", cfg["card"]), ("EVENT_DETAILS_PAGE", cfg["details"])):
            data = open(os.path.join(folder, name), "rb").read()
            shot = call("POST", "/appEventScreenshots", {"data": {"type": "appEventScreenshots",
                                                                  "attributes": {"fileName": name, "fileSize": len(data), "appEventAssetType": kind},
                                                                  "relationships": {"appEventLocalization": rel("appEventLocalizations", l["id"])}}})["data"]
            upload(data, shot["attributes"]["uploadOperations"])
            call("PATCH", f"/appEventScreenshots/{shot['id']}", {"data": {"type": "appEventScreenshots", "id": shot["id"], "attributes": {"uploaded": True}}})
        note(f"Event {loc}: texts and art")
    state = call("GET", f"/appEvents/{ev['id']}")["data"]["attributes"]["eventState"]
    note(f"Event {ev['id']}: {state}")


def submit_events():
    """Sends the In-App Events that are ready (draft or rejected) to App Review on their own, without a version."""
    a = app()
    evs = [e for e in get_all(f"/apps/{a['id']}/appEvents") if e["attributes"]["eventState"] in ("DRAFT", "READY_FOR_REVIEW", "REJECTED")]
    if not evs:
        note("No event waiting for review")
        return
    sub = call("POST", "/reviewSubmissions", {"data": {"type": "reviewSubmissions", "attributes": {"platform": "IOS"},
                                                        "relationships": {"app": {"data": {"type": "apps", "id": a["id"]}}}}})["data"]
    for e in evs:
        call("POST", "/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems", "relationships": {
            "reviewSubmission": rel("reviewSubmissions", sub["id"]), "appEvent": rel("appEvents", e["id"])}}})
        note(f"Event {e['attributes']['referenceName']} added")
    call("PATCH", f"/reviewSubmissions/{sub['id']}", {"data": {"type": "reviewSubmissions", "id": sub["id"],
                                                               "attributes": {"submitted": True}}})
    note("Events submitted for App Review")


def nominate():
    cfg = json.load(open(os.path.join(STORE, "nomination.json"), encoding="utf-8"))
    a = app()
    for st in ("DRAFT", "SUBMITTED"):
        for n in get_all(f"/nominations?filter[state]={st}&filter[relatedApps]={a['id']}"):
            if n["attributes"]["name"] == cfg["name"]:
                note(f"Nomination already {st}: {n['id']}")
                return
    attrs = {k: cfg[k] for k in ("type", "name", "description", "notes", "publishStartDate", "deviceFamilies", "locales",
                                 "supplementalMaterialsUris", "hasInAppEvents")}
    attrs["submitted"] = True
    rels = {"relatedApps": {"data": [{"type": "apps", "id": a["id"]}]},
            "supportedTerritories": {"data": [{"type": "territories", "id": t} for t in cfg["territories"]]}}
    if cfg.get("hasInAppEvents"):
        evs = [e for e in get_all(f"/apps/{a['id']}/appEvents") if e["attributes"]["eventState"] not in ("PAST", "ARCHIVED")]
        if evs:
            rels["inAppEvents"] = {"data": [{"type": "appEvents", "id": e["id"]} for e in evs]}
    n = call("POST", "/nominations", {"data": {"type": "nominations", "attributes": attrs, "relationships": rels}})["data"]
    note(f"Nomination sent: {n['id']} ({n['attributes'].get('state')})")


def accessibility():
    cfg = json.load(open(os.path.join(STORE, "accessibility.json"), encoding="utf-8"))
    a = app()
    for fam, flags in cfg.items():
        decl = next((d for d in get_all(f"/apps/{a['id']}/accessibilityDeclarations")
                     if d["attributes"]["deviceFamily"] == fam and d["attributes"]["state"] == "DRAFT"), None)
        if decl is None:
            decl = call("POST", "/accessibilityDeclarations", {"data": {"type": "accessibilityDeclarations",
                                                                        "attributes": {"deviceFamily": fam, **flags},
                                                                        "relationships": {"app": rel("apps", a["id"])}}})["data"]
        else:
            call("PATCH", f"/accessibilityDeclarations/{decl['id']}", {"data": {"type": "accessibilityDeclarations", "id": decl["id"], "attributes": flags}})
        call("PATCH", f"/accessibilityDeclarations/{decl['id']}", {"data": {"type": "accessibilityDeclarations", "id": decl["id"], "attributes": {"publish": True}}})
        on = [k[8:] for k, v in flags.items() if v]
        note(f"Accessibility {fam} published: {', '.join(on)}")


def cpp_shots(loc_id, folder):
    files = sorted(f for f in os.listdir(folder) if f.endswith(".png"))
    sets = get_all(f"/appCustomProductPageLocalizations/{loc_id}/appScreenshotSets")
    s = next((x for x in sets if x["attributes"]["screenshotDisplayType"] == "APP_IPHONE_67"), None)
    if s:
        for shot in get_all(f"/appScreenshotSets/{s['id']}/appScreenshots"):
            call("DELETE", f"/appScreenshots/{shot['id']}")
    else:
        s = call("POST", "/appScreenshotSets", {"data": {"type": "appScreenshotSets", "attributes": {"screenshotDisplayType": "APP_IPHONE_67"},
                                                         "relationships": {"appCustomProductPageLocalization": rel("appCustomProductPageLocalizations", loc_id)}}})["data"]
    for f in files:
        data = open(os.path.join(folder, f), "rb").read()
        shot = call("POST", "/appScreenshots", {"data": {"type": "appScreenshots", "attributes": {"fileName": f, "fileSize": len(data)},
                                                          "relationships": {"appScreenshotSet": rel("appScreenshotSets", s["id"])}}})["data"]
        upload(data, shot["attributes"]["uploadOperations"])
        call("PATCH", f"/appScreenshots/{shot['id']}", {"data": {"type": "appScreenshots", "id": shot["id"], "attributes": {
            "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
    return len(files)


def cpp():
    """Custom product pages: store/cpp/<page>/page.json {name, promotionalText: {locale: text}} and
    store/cpp/<page>/<locale>/*.png. Links come out as the product page URL with ?ppid=<page id>."""
    a = app()
    root = os.path.join(STORE, "cpp")
    pages = {p["attributes"]["name"]: p for p in get_all(f"/apps/{a['id']}/appCustomProductPages")}
    for slug in sorted(os.listdir(root)):
        if not os.path.exists(os.path.join(root, slug, "page.json")):
            continue
        cfg = json.load(open(os.path.join(root, slug, "page.json"), encoding="utf-8"))
        texts = cfg["promotionalText"]
        page = pages.get(cfg["name"])
        if page is None:
            inc = [{"type": "appCustomProductPageVersions", "id": "${v}", "relationships": {"appCustomProductPageLocalizations": {
                "data": [{"type": "appCustomProductPageLocalizations", "id": "${%s}" % loc} for loc in texts]}}}]
            inc += [{"type": "appCustomProductPageLocalizations", "id": "${%s}" % loc,
                     "attributes": {"locale": loc, "promotionalText": t}} for loc, t in texts.items()]
            page = call("POST", "/appCustomProductPages", {"data": {"type": "appCustomProductPages", "attributes": {"name": cfg["name"]},
                                                                    "relationships": {"app": rel("apps", a["id"]),
                                                                                      "appCustomProductPageVersions": {"data": [{"type": "appCustomProductPageVersions", "id": "${v}"}]}}},
                                                           "included": inc})["data"]
        vers = get_all(f"/appCustomProductPages/{page['id']}/appCustomProductPageVersions")
        v = next((x for x in vers if x["attributes"]["state"] in ("PREPARE_FOR_SUBMISSION", "REJECTED")), None)
        if v is None:
            note(f"{cfg['name']}: no editable version ({', '.join(x['attributes']['state'] for x in vers)})")
            continue
        locs = {l["attributes"]["locale"]: l for l in get_all(f"/appCustomProductPageVersions/{v['id']}/appCustomProductPageLocalizations")}
        for loc, t in texts.items():
            if loc in locs:
                l = locs[loc]
                call("PATCH", f"/appCustomProductPageLocalizations/{l['id']}", {"data": {"type": "appCustomProductPageLocalizations", "id": l["id"],
                                                                                          "attributes": {"promotionalText": t}}})
            else:
                l = call("POST", "/appCustomProductPageLocalizations", {"data": {"type": "appCustomProductPageLocalizations",
                                                                                 "attributes": {"locale": loc, "promotionalText": t},
                                                                                 "relationships": {"appCustomProductPageVersion": rel("appCustomProductPageVersions", v["id"])}}})["data"]
            n = cpp_shots(l["id"], os.path.join(root, slug, loc))
            note(f"{cfg['name']} {loc}: {n} screenshots, ppid={page['id']}")


def cancel():
    """Takes the open review submission back (to add a new build or more items), as Remove from Review does."""
    a = app()
    for sub in get_all(f"/reviewSubmissions?filter[app]={a['id']}&filter[platform]=IOS"):
        st = sub["attributes"].get("state")
        if st in ("WAITING_FOR_REVIEW", "READY_FOR_REVIEW", "UNRESOLVED_ISSUES"):
            call("PATCH", f"/reviewSubmissions/{sub['id']}", {"data": {"type": "reviewSubmissions", "id": sub["id"], "attributes": {"canceled": True}}})
            note(f"Review submission {sub['id']} ({st}) taken back")


def submit():
    a = app()
    v = version(a)
    sub = call("POST", "/reviewSubmissions", {"data": {"type": "reviewSubmissions", "attributes": {"platform": "IOS"},
                                                        "relationships": {"app": {"data": {"type": "apps", "id": a["id"]}}}}})["data"]
    item = lambda key, kind, id_: call("POST", "/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems", "relationships": {
        "reviewSubmission": rel("reviewSubmissions", sub["id"]), key: rel(kind, id_)}}})
    item("appStoreVersion", "appStoreVersions", v["id"])
    for e in get_all(f"/apps/{a['id']}/appEvents"):
        if e["attributes"]["eventState"] in ("DRAFT", "READY_FOR_REVIEW", "REJECTED"):
            try:
                item("appEvent", "appEvents", e["id"]); note(f"Event {e['attributes']['referenceName']} added")
            except Exception as ex:  # noqa: BLE001
                note(f"Event not added: {ex}")
    for p in get_all(f"/apps/{a['id']}/appCustomProductPages"):
        for cv in get_all(f"/appCustomProductPages/{p['id']}/appCustomProductPageVersions"):
            if cv["attributes"]["state"] in ("PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW", "REJECTED"):
                try:
                    item("appCustomProductPageVersion", "appCustomProductPageVersions", cv["id"]); note(f"Page {p['attributes']['name']} added")
                except Exception as ex:  # noqa: BLE001
                    note(f"Page not added: {ex}")
    call("PATCH", f"/reviewSubmissions/{sub['id']}", {"data": {"type": "reviewSubmissions", "id": sub["id"],
                                                               "attributes": {"submitted": True}}})
    note(f"Version {VERSION} submitted for App Review")


if __name__ == "__main__":
    try:
        {"status": status, "apply": apply, "screenshots": screenshots, "previews": previews,
         "submit": submit, "event": event, "submitevents": submit_events, "nominate": nominate, "accessibility": accessibility,
         "cpp": cpp, "cancel": cancel}[sys.argv[1]]()
    except Exception as e:  # noqa: BLE001 - show every failure as an annotation
        import traceback
        where = traceback.extract_tb(e.__traceback__)[-1]
        print(f"::error::{type(e).__name__} at line {where.lineno} ({where.line}): {e}")
        sys.exit(1)
