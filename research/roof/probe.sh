#!/bin/bash
# What this token can reach: download processes (id: title) on the new platform.
curl -s -H "Authorization: Bearer $DATAFORSYNINGEN_TOKEN" https://download.dataforsyningen.dk/processes > /tmp/p.json
python3 - <<'PY'
import json
d=json.load(open('/tmp/p.json'))
ps=d.get('processes',[])
lines=[f"{p['id']}={p.get('title','')[:40]}" for p in ps]
for i in range(0,len(lines),4):
    print("::notice::proc "+" | ".join(lines[i:i+4]))
PY
