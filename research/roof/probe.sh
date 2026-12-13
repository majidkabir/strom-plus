#!/bin/bash
# Which Dataforsyningen addresses answer with this token (status and the start of the answer).
echo "::notice::token length ${#DATAFORSYNINGEN_TOKEN}"
for u in \
  "https://api.dataforsyningen.dk/dhm_wcs_DAF?service=WCS&request=GetCapabilities&version=1.0.0" \
  "https://api.dataforsyningen.dk/wcs/dhm_wcs_DAF?service=WCS&request=GetCapabilities&version=1.0.0" \
  "https://api.dataforsyningen.dk/wcs/dhm?service=WCS&request=GetCapabilities&version=1.0.0" \
  "https://api.dataforsyningen.dk/wcs/dhm_wcs?service=WCS&request=GetCapabilities&version=1.0.0" \
  "https://api.dataforsyningen.dk/orto_foraar_DAF?service=WMS&request=GetCapabilities" \
  "https://api.dataforsyningen.dk/wms/orto_foraar_DAF?service=WMS&request=GetCapabilities" \
  "https://api.dataforsyningen.dk/wms/orto_foraar?service=WMS&request=GetCapabilities" \
  "https://api.dataforsyningen.dk/wms/dhm?service=WMS&request=GetCapabilities" ; do
  code=$(curl -s -o /tmp/p.txt -w '%{http_code}' "$u&token=$DATAFORSYNINGEN_TOKEN")
  echo "::notice::$code ${u%%\?*} $(head -c 160 /tmp/p.txt | tr -d '\n' | tr -s ' ')"
  case "$code" in 200) grep -o '<[a-z:]*[Nn]ame>[^<]*</[a-z:]*[Nn]ame>' /tmp/p.txt | head -40 | tr '\n' ' ' | cut -c1-900 | sed 's/^/::notice::names /';; esac
done
code=$(curl -s -o /tmp/p.txt -w '%{http_code}' -H "Authorization: Bearer $DATAFORSYNINGEN_TOKEN" https://download.dataforsyningen.dk/processes)
echo "::notice::$code download processes $(python3 -c "
import json
try:
  d=json.load(open('/tmp/p.txt')); ids=[p['id'] for p in d.get('processes',[])]
  print(len(ids), [i for i in ids if any(k in i.lower() for k in ('dhm','hoejde','hojde','hjde','overflade','orto','skr'))][:20])
except Exception as e: print(open('/tmp/p.txt').read()[:200])
")"
for u in "https://api.dataforsyningen.dk/rest/skraafoto_api/v1.0/collections" "https://api.dataforsyningen.dk/skraafoto_api/v1.0/collections"; do
  code=$(curl -s -o /tmp/p.txt -w '%{http_code}' "$u?token=$DATAFORSYNINGEN_TOKEN"); echo "::notice::$code $u $(head -c 120 /tmp/p.txt)"
done
