#!/bin/bash
# Datafordeleren: does the key work, and what the DHM coverages and orthophoto layers are called.
for u in "https://wcs.datafordeler.dk/DHMNedboer/dhm_wcs/1.0.0/WCS?service=WCS&version=1.0.0&request=GetCapabilities" \
         "https://wms.datafordeler.dk/GeoDanmarkOrto/orto_foraar/1.0.0/WMS?service=WMS&request=GetCapabilities"; do
  code=$(curl -s -o /tmp/p.txt -w '%{http_code}' "$u&apikey=$DATAFORDELER_APIKEY")
  echo "::notice::$code ${u%%\?*} $(grep -o '<[a-zA-Z:]*[Nn]ame>[^<]*</' /tmp/p.txt | sed 's/<[^>]*>//;s/<\///' | head -20 | tr '\n' ',' | cut -c1-400) $(head -c 150 /tmp/p.txt | tr -d '\n')"
done
