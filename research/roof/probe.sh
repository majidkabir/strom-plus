#!/bin/bash
# The QGIS plugin's layer list names every Dataforsyningen service; try the height and photo ones with the token.
curl -s https://qgisplugin.dataforsyningen.dk/qgis_plugin_dataforsyningen_datafordeler_udentoken.qlr > /tmp/l.qlr
python3 - <<'PY' > /tmp/svc.txt
import re, urllib.parse
t = open('/tmp/l.qlr', encoding='utf-8', errors='replace').read()
urls = set()
for m in re.finditer(r'url=([^&"\'<\s]+)', t):
    u = urllib.parse.unquote(m.group(1)).split('?')[0]
    if re.search(r'dhm|orto|hojde|hoejde|wcs|skraa', u, re.I):
        urls.add(u)
layers = set(re.findall(r'layers=([^&"\'<\s]+)', t))
print("\n".join(sorted(urls)))
print("LAYERS " + " ".join(sorted(l for l in layers if re.search(r'dhm|orto|overflade|terr', l, re.I)))[:900])
PY
echo "::notice::services $(grep -v LAYERS /tmp/svc.txt | tr '\n' ' ' | cut -c1-900)"
echo "::notice::$(grep LAYERS /tmp/svc.txt)"
for u in $(grep -v LAYERS /tmp/svc.txt | head -12); do
  kind=WMS; case "$u" in *wcs*|*WCS*) kind=WCS;; esac
  code=$(curl -s -o /tmp/p.txt -w '%{http_code}' "$u?service=$kind&request=GetCapabilities&token=$DATAFORSYNINGEN_TOKEN")
  echo "$code $u $(grep -o '<[a-zA-Z:]*[Nn]ame>[^<]*</' /tmp/p.txt | sed 's/<[^>]*>//;s/<\///' | head -12 | tr '\n' ',')" >> /tmp/res.txt
done
sed 's/^/::notice::/' /tmp/res.txt | cut -c1-500 | head -8
