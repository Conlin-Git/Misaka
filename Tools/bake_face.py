"""Bake expression decals in the built-in model's frontal bind projection."""
from pathlib import Path
import io
import zipfile
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "Brand" / "Face"
OUT.mkdir(exist_ok=True)
with zipfile.ZipFile(ROOT / "Assets/OtohaModel.zip") as model:
    vertices = np.frombuffer(model.read("character.vertex"), "<f4").reshape(-1, 8)
    triangles = np.frombuffer(model.read("character.tri"), "<u4").reshape(-1, 3)
    texture = np.asarray(Image.open(io.BytesIO(model.read("uniform.jpg"))).convert("RGB"))

# Pixel coordinates here are also used by the compact decal mesh in Face.swift.
size = (480, 600)
x = (vertices[:, 0] + .1) * 2400
y = (1.17 - vertices[:, 1]) * 2400
rgb = np.zeros((600, 480, 3), np.uint8)
depth = np.full((600, 480), -1.)
for tri in triangles[(y[triangles].min(1) < 435) & (y[triangles].max(1) > 215)]:
    xx, yy = x[tri], y[tri]
    l, r = max(0, int(xx.min())), min(480, int(xx.max()) + 2)
    t, b = max(0, int(yy.min())), min(600, int(yy.max()) + 2)
    den = (xx[1]-xx[0])*(yy[2]-yy[0])-(xx[2]-xx[0])*(yy[1]-yy[0])
    if r <= l or b <= t or abs(den) < .0001:
        continue
    px, py = np.meshgrid(np.arange(l, r)+.5, np.arange(t, b)+.5)
    a = ((yy[1]-yy[2])*(px-xx[2])+(xx[2]-xx[1])*(py-yy[2]))/den
    c = ((yy[2]-yy[0])*(px-xx[2])+(xx[0]-xx[2])*(py-yy[2]))/den
    weights = np.stack([a, c, 1-a-c], -1)
    z = weights @ vertices[tri, 2]
    patch = depth[t:b, l:r]
    use = (weights.min(-1) >= 0) & (z > patch)
    patch[use] = z[use]
    uv = weights[use] @ vertices[tri, 6:8]
    h, w = texture.shape[:2]
    rgb[t:b, l:r][use] = texture[((1-uv[:, 1])*h).astype(int)%h, (uv[:, 0]*w).astype(int)%w]

X, Y = np.meshgrid(np.arange(480), np.arange(600))
def polygon(points, feather=1.1):
    mask = Image.new("L", size)
    ImageDraw.Draw(mask).polygon(points, fill=255)
    return np.array(mask.filter(ImageFilter.GaussianBlur(feather))) / 255

def export(name, color, alpha, box):
    rgba = np.dstack([np.clip(color, 0, 255), np.clip(alpha*255, 0, 255)]).astype("uint8")
    Image.fromarray(rgba).crop(box).save(OUT / (name+".png"), optimize=True)

eye_box = (100, 222, 374, 354)
mouth_box = (181, 382, 300, 434)
# Keep the fringe above the lash line. Restore skin from just below each eye.
left = polygon([(119,262),(147,260),(181,271),(205,280),(208,314),(202,342),(144,344),(124,330),(117,305)])
right = polygon([(272,284),(292,266),(336,260),(364,267),(364,310),(347,341),(298,348),(271,328)])
eye_mask = np.maximum(left, right)
# Select connected strands only, leaving isolated dark eyelashes in the mask.
hair_color = (rgb[:,:,0]>45)&(rgb[:,:,0]<155)&(rgb[:,:,1]<97)&(Y<294)
fringe = Image.fromarray((hair_color*255).astype("uint8")).copy()
for px in range(75,340,2):
    for py in (229,245,258):
        if fringe.getpixel((px,py))==255: ImageDraw.floodfill(fringe,(px,py),128)
eye_mask[np.asarray(fringe)==128] = 0
cx = np.where(X<240, 162, 318)
dx = (X-cx)/40
base = 311 - 4*dx**2

# Smooth nearby skin samples into the area hidden by the neutral eye artwork.
r,g,b = rgb.astype(float).transpose(2,0,1)
valid = (r>192)&(g>135)&(g<222)&(r-g>27)&(g-b>10)
def blurred(values):
    kernel = np.exp(-.5*(np.arange(-48,49)/16)**2)
    kernel /= kernel.sum()
    smooth = lambda row: np.convolve(row,kernel,mode="same")
    return np.apply_along_axis(smooth,0,np.apply_along_axis(smooth,1,values.astype(float)))
weight = blurred(valid*255)
skin = np.stack([blurred(valid*channel)*255/np.maximum(1,weight) for channel in (r,g,b)],axis=2)
def eyes(mood, step):
    blink = step / 4
    squint = {"neutral":0, "smile":.30, "angry":.23}[mood]
    shut = squint + (1-squint)*blink
    color = skin.copy()
    slant = (np.where(X<240, dx, -dx)*8 if mood=="angry" else -3*(1-dx**2) if mood=="smile" else 0)
    lid = base + slant
    if shut < .99:
        sy = (Y-lid) / (1-shut) + base
        valid = (sy>268) & (sy<341)
        color[valid] = rgb[np.clip(sy[valid].astype(int),0,599), X[valid]]
    else:
        arc = 306 + 7*np.minimum(1,dx**2) - np.where(X<240,-dx,dx)*2 + slant
        width = 2.0*np.clip(1-dx**4,0,1)
        line = np.clip(width+.65-np.abs(Y-arc),0,1)[:,:,None]
        color = color*(1-line) + np.array([62,36,30])*line
    alpha = eye_mask.copy()
    if mood=="angry":
        # Draw brows independently of the iris. The hair mask keeps the bangs in front.
        brow = np.maximum(polygon([(263,258),(306,231),(348,227),(352,249),(309,265),(266,284)]),
                          polygon([(134,234),(175,239),(214,259),(216,283),(167,262),(133,249)]))
        brow[np.asarray(fringe)==128] = 0
        u = np.where(X<240, (X-139)/72, (343-X)/72)
        brow_y = 241 + 33*u*u
        thickness = 2.9*np.clip(np.sin(np.pi*np.clip(u,0,1))**.55,0,1)
        line = np.clip(thickness+.55-np.abs(Y-brow_y),0,1)*((u>0)&(u<1))
        paint = skin*(1-line[:,:,None])+np.array([85,48,37])*line[:,:,None]
        color = np.where((brow>0)[:,:,None],paint,color)
        alpha = np.maximum(alpha,brow)
    export(f"{mood}-eye-{step}",color,alpha,eye_box)
for mood in ("neutral","smile","angry"):
    for step in range(5):
        if mood!="neutral" or step: eyes(mood,step)

mouth_mask = polygon([(190,397),(219,394),(273,393),(287,399),(280,419),(240,431),(200,422)], feather=3.8)
for mood in ("neutral","smile","angry"):
    for step in range(5):
        if mood=="neutral" and step==0: continue
        # The ink and inside of the mouth share a tapered outline.
        w = {"neutral":28,"smile":40,"angry":24}[mood] - step*.9
        u = (X-240)/w
        taper = np.clip(1-u*u,0,1)
        curve = {"neutral":3,"smile":11,"angry":-5}[mood]
        seam = 406 + curve*taper - (3 if mood=="smile" else 0)
        upper = seam - step*1.6*taper
        lower = seam + (step*2.45+2.3)*taper
        color = skin.copy()
        inside = (np.clip(Y-upper+0.6,0,1)*np.clip(lower-Y+.6,0,1)*(np.abs(u)<1))[:,:,None]
        tongue = np.clip((Y-(lower-step*.85))/2,0,1)[:,:,None]
        ink = np.array([116,49,53])*(1-tongue)+np.array([205,109,112])*tongue
        color = color*(1-inside)+ink*inside
        export(f"{mood}-mouth-{step}",color,mouth_mask,mouth_box)
