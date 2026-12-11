"""Draws the Safe Clean app icon and DMG background (used when assets/ has no images).
Usage: python3 tools/make_assets.py assets     (needs Pillow: pip install pillow)"""
from PIL import Image, ImageDraw, ImageFilter, ImageFont
import math, os, sys
out = sys.argv[1] if len(sys.argv) > 1 else "assets"
os.makedirs(out, exist_ok=True)
S = 4

def font(size, italic=False):
    names = (["/System/Library/Fonts/Supplemental/Arial Italic.ttf",
              "/usr/share/fonts/opentype/inter/Inter-LightItalic.otf"] if italic else
             ["/System/Library/Fonts/Supplemental/Arial Bold.ttf",
              "/usr/share/fonts/opentype/inter/Inter-SemiBold.otf"])
    for n in names:
        if os.path.exists(n):
            return ImageFont.truetype(n, size)
    return ImageFont.load_default(size=size)
LIME=(214,255,0); INK=(31,32,28)

def lerp(a,b,t): return tuple(int(a[i]+(b[i]-a[i])*t) for i in range(3))

def hatch(draw, box, color, spacing, width):
    x0,y0,x1,y1 = box; h=y1-y0
    x = x0 - h
    while x < x1:
        draw.line([(x, y1), (x+h, y0)], fill=color, width=width); x += spacing

def icon():
    W=1024*S; m=100*S; r=185*S
    img=Image.new("RGBA",(W,W),(0,0,0,0))
    sh=Image.new("RGBA",(W,W),(0,0,0,0)); ImageDraw.Draw(sh).rounded_rectangle([m,m+14*S,W-m,W-m+14*S],r,fill=(0,0,0,120))
    img.alpha_composite(sh.filter(ImageFilter.GaussianBlur(18*S)))
    body=Image.new("RGBA",(W,W)); bd=ImageDraw.Draw(body)
    for y in range(0,W,S):
        bd.rectangle([0,y,W,y+S],fill=lerp((44,46,40),(20,21,18),y/W)+(255,))
    mask=Image.new("L",(W,W),0); ImageDraw.Draw(mask).rounded_rectangle([m,m,W-m,W-m],r,fill=255)
    img.paste(body,(0,0),mask)
    # rings top-right
    rings=Image.new("RGBA",(W,W),(0,0,0,0)); rd=ImageDraw.Draw(rings)
    for i in range(9):
        rr=(90+i*42)*S; cx=(860-i*14)*S; cy=(190+i*10)*S
        rd.ellipse([cx-rr,cy-rr,cx+rr,cy+rr],outline=(255,255,255,26),width=3*S)
    clip=Image.new("RGBA",(W,W),(0,0,0,0)); clip.paste(rings,(0,0),mask); img.alpha_composite(clip)
    d=ImageDraw.Draw(img)
    # bar
    bx0,bx1,by0,by1=220*S,804*S,600*S,690*S
    bar=Image.new("RGBA",(W,W),(0,0,0,0)); bdr=ImageDraw.Draw(bar)
    bdr.rectangle([bx0,by0,bx1,by1],fill=(255,255,255,14))
    hatch(bdr,(bx0,by0,bx1,by1),(255,255,255,50),30*S,9*S)
    bm=Image.new("L",(W,W),0); ImageDraw.Draw(bm).rounded_rectangle([bx0,by0,bx1,by1],45*S,fill=255)
    c2=Image.new("RGBA",(W,W),(0,0,0,0)); c2.paste(bar,(0,0),bm); img.alpha_composite(c2)
    fx=600*S
    d.rounded_rectangle([bx0,by0,fx,by1],45*S,fill=LIME+(255,))
    # glow knob
    glow=Image.new("RGBA",(W,W),(0,0,0,0)); gd=ImageDraw.Draw(glow)
    kr=78*S; ky=(by0+by1)//2
    gd.ellipse([fx-kr*1.6,ky-kr*1.6,fx+kr*1.6,ky+kr*1.6],fill=LIME+(150,))
    img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(40*S)))
    d=ImageDraw.Draw(img)
    d.ellipse([fx-kr,ky-kr,fx+kr,ky+kr],fill=(236,255,170,255),outline=(255,255,255,255),width=4*S)
    for dy in (-26,0,26):
        d.ellipse([fx-9*S,ky+dy*S-9*S,fx+9*S,ky+dy*S+9*S],fill=INK+(255,))
    # sparkle
    def star(cx,cy,R,rr,fill):
        pts=[]
        for k in range(8):
            a=math.pi/2+k*math.pi/4; rad=R if k%2==0 else rr
            pts.append((cx+rad*math.cos(a),cy-rad*math.sin(a)))
        d.polygon(pts,fill=fill)
    star(400*S,360*S,150*S,32*S,LIME+(255,))
    star(590*S,250*S,58*S,13*S,(255,255,255,235))
    star(250*S,220*S,38*S,9*S,(255,255,255,170))
    img.resize((1024,1024),Image.LANCZOS).save(f"{out}/AppIcon.png")

def bg(scale):
    k=scale*S; W,H=660*k,400*k
    img=Image.new("RGB",(W,H)); d=ImageDraw.Draw(img)
    for y in range(0,H,S): d.rectangle([0,y,W,y+S],fill=lerp((230,230,235),(201,219,211),y/H))
    y=190*k
    d.line([(270*k,y),(384*k,y)],fill=INK,width=int(4*k))
    d.polygon([(398*k,y),(378*k,y-13*k),(378*k,y+13*k)],fill=INK)
    fb=font(int(22*k)); fi=font(int(22*k), italic=True)
    t1="Drag Safe Clean "; t2="into Applications"
    w1=d.textlength(t1,font=fb); w2=d.textlength(t2,font=fi); x=(W-w1-w2)/2
    d.text((x,312*k),t1,font=fb,fill=INK); d.text((x+w1,312*k),t2,font=fi,fill=INK)
    # lime pill + hatch accent
    d.rounded_rectangle([250*k,358*k,360*k,370*k],int(6*k),fill=LIME)
    tmp=Image.new("RGBA",(W,H),(0,0,0,0)); td=ImageDraw.Draw(tmp)
    hatch(td,(366*k,358*k,410*k,370*k),INK+(90,),int(6*k),int(1.6*k))
    msk=Image.new("L",(W,H),0); ImageDraw.Draw(msk).rounded_rectangle([366*k,358*k,410*k,370*k],int(6*k),fill=255)
    img=img.convert("RGBA"); c=Image.new("RGBA",(W,H),(0,0,0,0)); c.paste(tmp,(0,0),msk); img.alpha_composite(c)
    img.convert("RGB").resize((660*scale,400*scale),Image.LANCZOS).save(f"{out}/dmg-background{'@2x' if scale==2 else ''}.png")

icon(); bg(1); bg(2)
print("Images written to", out)
