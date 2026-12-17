"""In-app event art for the solar page: the real aerial photo of the owner's own house (SDFI GeoDanmark
orthophoto 2026, 10 cm, fetched by worker/lab/event-photo.mjs), warmed by sunlight, its roof traced in gold.

  python3 event.py <photo prefix> <roof lab json> <out>   (prefix: .../event-geodanmark_2026_10cm)
  -> card.png (1920x1080) and details.png (1080x1920)"""
import json, math, sys
from PIL import Image, ImageDraw, ImageFilter, ImageEnhance, ImageChops

def utm(lat, lon):
    a=6378137; f=1/298.257222101; k0=0.9996; e2=f*(2-f); ep2=e2/(1-e2)
    p=math.radians(lat); l=math.radians(lon); l0=math.radians(9)
    N=a/math.sqrt(1-e2*math.sin(p)**2); T=math.tan(p)**2; C=ep2*math.cos(p)**2; A=math.cos(p)*(l-l0)
    M=a*((1-e2/4-3*e2**2/64-5*e2**3/256)*p-(3*e2/8+3*e2**2/32+45*e2**3/1024)*math.sin(2*p)+(15*e2**2/256+45*e2**3/1024)*math.sin(4*p)-(35*e2**3/3072)*math.sin(6*p))
    x=500000+k0*N*(A+(1-T+C)*A**3/6+(5-18*T+T*T+72*C-58*ep2)*A**5/120)
    y=k0*(M+N*math.tan(p)*(A*A/2+(5-T+9*C+4*C*C)*A**4/24+(61-58*T+T*T+600*C-330*ep2)*A**6/720))
    return x,y

LAT, LON = 55.638921, 12.596145
X0, Y0 = utm(LAT, LON)
parts = json.load(open(sys.argv[2]))['parts']

def make(src, wm, hm, crop, out_size, out):
    im = Image.open(src).convert('RGB'); W, H = im.size
    def px(X, Y): return ((X-(X0-wm/2))/wm*W, ((Y0+hm/2)-Y)/hm*H)
    l, t, cw, ch = crop
    s = out_size[0]/cw
    tr = lambda p: ((p[0]-l)*s, (p[1]-t)*s)
    im = im.crop((l, t, l+cw, t+ch)).resize(out_size, Image.LANCZOS)
    im = im.filter(ImageFilter.UnsharpMask(radius=2, percent=60, threshold=2))
    im = ImageEnhance.Color(im).enhance(1.22); im = ImageEnhance.Contrast(im).enhance(1.12); im = ImageEnhance.Brightness(im).enhance(1.04)
    w, h = out_size
    # warm sunlight from the top right
    light = Image.new('RGB', out_size, (255, 196, 90))
    mask = Image.new('L', out_size, 0); d = ImageDraw.Draw(mask)
    cx, cy = w*1.02, -h*0.05
    R = max(w, h)*0.85
    for i in range(60, 0, -1):
        r = R*i/60; d.ellipse((cx-r, cy-r, cx+r, cy+r), fill=int(150*(1-i/60)**1.6))
    im = Image.composite(ImageChops.screen(im, light), im, mask)
    # dark lower left for Apple's title
    shade = Image.new('L', out_size, 0); d = ImageDraw.Draw(shade)
    for yy in range(h):
        v = max(0, (yy/h-0.45)/0.55)
        d.line([(0, yy), (w, yy)], fill=int(175*v**1.4))
    side = Image.linear_gradient('L').rotate(90).resize(out_size)  # dark on the left
    shade = ImageChops.multiply(shade, Image.eval(side, lambda v: 255 - int(v*0.55)))
    im = Image.composite(Image.new('RGB', out_size, (8, 20, 52)), im, shade)
    # the house, traced: soft golden glow, then a clean line
    glow = Image.new('L', out_size, 0); g = ImageDraw.Draw(glow)
    for part in parts:
        pts = [tr(px(*p)) for p in part]
        g.line(pts+[pts[0]], fill=255, width=int(18*s/1.1), joint='curve')
    glow = glow.filter(ImageFilter.GaussianBlur(14*s))
    im = Image.composite(Image.new('RGB', out_size, (255, 205, 80)), im, glow.point(lambda v: int(v*0.85)))
    d = ImageDraw.Draw(im)
    for part in parts:
        pts = [tr(px(*p)) for p in part]
        d.line(pts+[pts[0]], fill=(255, 236, 170), width=max(3, int(4*s)), joint='curve')
    im.save(out, optimize=False)

src = sys.argv[1]
make(f'{src}-wide.jpg', 64, 36, (0, 0, 2560, 1440), (1920, 1080), sys.argv[3]+'/card.png')
make(f'{src}-tall.jpg', 30, 53.3, (70, 249, 1300, 2311), (1080, 1920), sys.argv[3]+'/details.png')
