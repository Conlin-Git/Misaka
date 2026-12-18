"""Build the skinned garments in the fitted character's bind space (millimetres).
Prebake cotton.png with bake_jersey.swift and denim.jpg with project_denim.swift.
Run with Blender 4.5 bpy:
python3 Tools/tailor.py Build/ShiomiOtoha.app/Contents/Resources Resources/Clothing Build/Otoha-clothes.blend
The binary plists store the mesh, material groups, bone names and original faces replaced.
"""
from collections import defaultdict
from pathlib import Path
import plistlib
import sys
import numpy as np

import bpy
import finish_clothing as blender

source, out, project = map(Path, sys.argv[1:])
blender.start(out)
vertices = np.fromfile(source/'character.figure', '<f4').reshape(-1, 8)
faces = np.fromfile(source/'character.tri', '<u4').reshape(-1, 3)
cx, cy, cz = vertices[faces, :3].mean(1).T * 1000
ax = abs(cx)
# Sample the original atlas per face so sock and skirt masks stay exact
# around the brown loafers and bare calves.
_atlas = bpy.data.images.load(str((source/'uniform.jpg').resolve()))
_aw, _ah = _atlas.size
_apx = np.array(_atlas.pixels[:], dtype=np.float32).reshape(_ah, _aw, 4)
_fuv = vertices[faces, 6:8].mean(1)
_frgb = _apx[np.clip((_fuv[:,1]*_ah).astype(int),0,_ah-1),
             np.clip((_fuv[:,0]*_aw).astype(int),0,_aw-1), :3] * 255
bpy.data.images.remove(_atlas)
_skin_face = (_frgb[:,0] > 208) & (_frgb[:,1] > 164) & (_frgb[:,0] - _frgb[:,2] > 38)
_loafer_face = (cy < 78) & (_frgb[:,0] > _frgb[:,1] * 1.22) & (_frgb[:,0] < 165)
sock_faces = (cy > 48) & (cy < 282) & (ax < 130) & ~_skin_face & ~_loafer_face
skirt_faces = (cy > 575) & (cy < 725) & (ax < 145) & (_frgb[:,0] < 115) & (_frgb[:,1] < 105) & (_frgb[:,2] < 100)
# Also hide inner pelvis/glute skin completely enclosed inside the top of the skirt.
inner_seat = (cy > 645) & (cy < 708) & (ax < 95) & (cz < -35) & _skin_face
skirt_hide = skirt_faces | inner_seat
# Preserve the original school uniform sweater vest & ribbed hem along its exact
# bright-beige boundary (R >= 145), excluding dark skirt-shadow transition faces.
vest_faces = (cy > 674) & (cy < 760) & (ax < 130) & (_frgb[:,0] >= 145) & ~_skin_face
# Cut the old sewn garment below the vest hem and hide the skirt, inner pelvis skin and socks.
lower = ((ax < 130) & (cy < 738) & ~vest_faces) | skirt_faces
shoe = (cy < 76) & ~sock_faces
sleeve = (ax-64)*.83 - (cy-925)*.56
head = (cy > 993) | ((cy > 948) & (cz < -54)) | ((cy > 965) & (ax > 40)) | ((cy > 980) & (cz > 1))
# Keep the roots of the sewn pleats under the short tee's skirt band.
# A horizontal cut through the folds opens slivers during a seated bend.
# The old vest dips lower at the front. Hide its last triangles behind the
# new waistband, keeping the back pleats and the 683 mm lower rim covered.
cutline = np.where(cz > 0, 690, 695)
upper = (cy >= 682) & ((cy >= cutline) | (ax >= 130)) & (ax < 168) & ((ax < 95) | (sleeve < 103)) & ~head
upper |= (sleeve >= 92) & (sleeve < 257) & (ax > 116) & (cy > 735) & (cy < 910)


def smooth(x, lo, hi):
    t = min(1, max(0, (x-lo)/(hi-lo)))
    return t*t*(3-2*t)


def mix(a, b, t):
    return a+(b-a)*t


class Mesh:
    def __init__(self):
        self.points, self.uv, self.weights, self.bones = [], [], [], []
        self.parts = defaultdict(list)

    def row(self, points, material, previous=None, flip=False):
        start = len(self.points)
        for position, weights, uv in points:
            self.points.append(position)
            self.uv.append(uv)
            self.weights.append(weights)
        if previous is not None:
            for k in range(len(self.points)-start-1):
                a, b = previous+k, start+k
                self.parts[material].extend([(a,b+1,a+1),(a,b,b+1)] if flip else [(a,a+1,b+1),(a,b+1,b)])
        return start

    def save(self, name, hide):
        blender.finish(self, name)
        if name == 'jeans':
            assert len(self.support)==len(self.points) and np.isfinite(self.support).all()
            (out/'jeans-pelvis.bin').write_bytes(self.support.tobytes())
            (out/'jeans-rise.bin').write_bytes(self.rise_follow.tobytes())
        pos = np.asarray(self.points, dtype=float)
        norms = np.zeros_like(pos)
        for group in self.parts.values():
            corners = pos[np.asarray(group)]
            n = np.cross(corners[:,1]-corners[:,0],corners[:,2]-corners[:,0])
            for index in np.asarray(group).T:
                np.add.at(norms, index, n)
        # Smooth the duplicated vertices along panel seams, even across UV boundaries.
        _, weld = np.unique(pos.round(4),axis=0,return_inverse=True)
        summed = np.zeros_like(norms)
        np.add.at(summed, weld, norms)
        normals = summed[weld]
        normals /= np.maximum(np.linalg.norm(normals,axis=1,keepdims=True),1e-9)
        data = np.column_stack([pos*.001,normals,self.uv]).astype('<f4')
        ids = np.zeros((len(data),4),dtype='<u2')
        weights = np.zeros((len(data),4),dtype='<f4')
        for i, influences in enumerate(self.weights):
            for k, (bone, w) in enumerate(influences.items()):
                if bone not in self.bones:
                    self.bones.append(bone)
                ids[i,k] = self.bones.index(bone)
                weights[i,k] = w
        assert np.allclose(weights.sum(1),1) and (weights>=0).all()
        assert np.isfinite(data).all() and not any('Skirt' in b for b in self.bones)
        parts = [dict(finish=k, indices=np.array(v,dtype='<u4').tobytes()) for k,v in self.parts.items()]
        with (out/(name+'.mesh')).open('wb') as f:
            plistlib.dump(dict(vertices=data.tobytes(),joints=ids.tobytes(),weights=weights.tobytes(),
                               bones=self.bones,parts=parts,hidden=np.packbits(hide,bitorder='little').tobytes(),
                               faceCount=len(hide)),f,fmt=plistlib.FMT_BINARY)


def ellipse(count=48):
    for i in range(count+1):
        a = 2*np.pi*i/count
        yield np.sin(a), np.cos(a), i/count


# Use one smooth cutting block for both sides of the waistband. Interpolating
# slopes stops a change of ring spacing from becoming a visible corner.
block = np.array([(660,76,53,-10),(682,87,60,-10),(694,85,59,-9),(708,81,57,-7),
                  (731,77.5,53.5,-6),(747,72.2,50.8,-5.2),(759,68.4,48.5,-4.2),
                  (775,64,46,-3),(792,62,43,-2),(806,60,41,-2),(821,57,38,-2)])
slopes = np.gradient(block[:,1:],block[:,0],axis=0)


def torso(h):
    i = np.clip(block[:,0].searchsorted(h)-1,0,len(block)-2)
    span = block[i+1,0]-block[i,0]
    t = (h-block[i,0])/span
    return (mix(block[i,1:],block[i+1,1:],t*t*(3-2*t))
            +span*t*(1-t)*((1-t)*slopes[i]-t*slopes[i+1]))


def rise(angle):
    # A gently scooped front and a slightly higher back under the yoke.
    c = np.cos(angle)
    return 750-4*c-3*max(c,0)**3+.6*np.sin(3*angle+.5)


def band(angle, drop, offset=0):
    s,c = np.sin(angle),np.cos(angle)
    h = rise(angle)-drop
    rx,rz,z = torso(h)
    welt = .7*np.exp(-((drop-19)/1.25)**2)-.47*np.exp(-((drop-21.2)/.8)**2)
    ease = 2.45+.65*smooth(drop,0,18)+1.25*smooth(drop,18,30)
    overlap = .85*np.exp(-((angle-.05)/.12)**2)
    d = ease+welt+overlap+offset
    return np.array([(rx+d)*s,h,z+(rz+d)*c])


def jeans():
    mesh = Mesh()
    # Ring controls: elevation, centre of leg, half width, centre depth, half depth.
    shape = np.array([
        # Let the back of the calf take up the ease. The front follows
        # the shin into a straighter, slightly open turned hem.
        (115,61,38,-28,38), (150,61,37,-29,37), (195,60,37,-30,38),
        (244,59,39,-30,40), (278,58,40.5,-29,42), (304,58,40.5,-27,42),
        (340,56,39,-22,40), (370,54,38,-18,39), (396,53,38.5,-15,40),
        (435,52,41,-11,41), (478,51,44,-9,43), (520,51,47,-8,46),
        (563,50,49,-8,49), (590,50,50,-8,51),
        (615,50,51,-10,55), (656,52,52,-11,63)])
    heights = sorted(set(range(115,615,9)) | {116,118,125,127,615,625,635,645,655,667,680,688,694,700,706,712,717,722,726,728,729,730,731,732,736,741,746,748,749,750})
    for side, leg, opposite in [(1,'Left','Right'),(-1,'Right','Left')]:
        previous = None
        for h in heights:
            centre, width, depth, radius = (np.interp(h,shape[:,0],col) for col in shape.T[1:])
            merge = smooth(h,540,615)
            knee = smooth(h,345,448)
            points = []
            for sn, cs, u in ellipse(64):
                if h>615 and u>.5:
                    break
                # Close the inseam on the sagittal plane. The two panels share
                # positions and weights on the complete rise, from fly to back.
                x = mix(centre+width*sn, (centre+width)*max(sn,0),merge)
                ripple = np.exp(-((h-385)/39)**2)*np.sin(h*.17+sn*2.5+side)*1.0
                ripple += np.exp(-((h-641)/39)**2)*np.sin(h*.24+sn*4)*.75
                ripple += .55*np.sin(sn*9+cs*5+h*.019)*smooth(530-h,0,180)
                if h in (116,125):
                    ripple += .8
                x += sn*ripple*(1-merge)
                z = depth+(radius+mix(ripple,0,merge*(1-abs(sn))))*cs
                y = h+min(sn,0)*merge*17-6*cs*smooth(h,685,750)
                y += (1.6*sn+1.1*cs)*smooth(175-h,0,60)
                if h>656:
                    # Join the fullest hip to the waistband with one tangent-
                    # continuous curve. Avoid a shelf below the pocket openings.
                    angle = side*2*np.pi*u
                    if h>=725:
                        cut = band(angle,750-h)
                    else:
                        t = (h-656)/69
                        seat = np.array([side*104*sn,656,-11+63*cs])
                        end = band(angle,25)
                        slope = (band(angle,24)-band(angle,26))/2
                        slope[1] = 1
                        cut = mix(seat,end,t*t*(3-2*t))
                        cut += 69*t*(1-t)*((1-t)*np.array([0,1,0])-t*slope)
                    x,y,z = cut*[side,1,1]
                hip = smooth(y,578,715)
                same = mix(1, .5+.5*smooth(x,0,38),merge)
                weights = {leg+'Leg':1-knee,leg+'UpLeg':knee*(1-hip)*same,
                           opposite+'UpLeg':knee*(1-hip)*(1-same),'Hips':hip*knee}
                panel = (512 if side>0 else 0)+.5+511*u
                points.append(((side*x,y,z),weights,(panel/1024,(750-h)/635)))
            previous = mesh.row(points,'denim',previous,side<0)
        # Fold the band in toward the waist so its top edge has a visible
        # thickness and meets the torso, including in the side view.
        for inset,drop in [(.45,-.42),(1.3,-.48),(2.3,.10),(3.7,2.8),(4.5,6.5)]:
            rim = []
            for sn,cs,u in ellipse(64):
                if u>.5:
                    break
                panel = (512 if side>0 else 0)+.5+511*u
                rim.append((band(side*2*np.pi*u,drop,-inset),{'Hips':1},(panel/1024,(1.7+abs(drop))/635)))
            previous = mesh.row(rim,'denim',previous,side<0)
    # Bare ankles close inside the shoe opening.
    for side, leg in [(1,'Left'),(-1,'Right')]:
        previous = None
        for h,r,depth in [(32,19,-17),(40,22,-23),(55,21,-26),(69,19,-29),(83,18,-30),(101,18,-30),(131,20,-31),(155,22,-31)]:
            shin = smooth(h,44,92)
            previous = mesh.row([((side*61+r*s,h,depth+(r+3)*c),
                                  {leg+'Leg':shin,leg+'Foot':1-shin},(u,h*.006))
                                 for s,c,u in ellipse(32)],'skin',previous)
    blender.tailor_band(mesh,band)
    mesh.save('jeans',lower & ~shoe)


def tee():
    mesh = Mesh()
    # Layout in bake_jersey.swift. The two sleeves have their own grain
    # and cuff direction. Leave a gutter between charts for mip filtering.
    def body_uv(u, h):
        return u, (24 + 640*(h-792)/170)/1024

    def sleeve_uv(u, v):
        return (16 + (1024 if side < 0 else 0) + 992*u)/2048, (736 + 384*v)/1024

    # The short top has its own lower edge. The narrow waist behind it is
    # anchored independently so a bend cannot open a gap above the belt.
    # Denser loops just around the navel. Its recess and shadow follow the torso
    # through a bend, with no separate decal or floating patch of geometry.
    angles = sorted(set(np.linspace(-np.pi,np.pi,65)) | {i*.013 for i in range(-7,8)})
    previous = None
    for h in sorted(set(block[:,0]) | set(range(733,757,2)) | set(range(756,778)) | {784,799}):
        rx,rz,centre = torso(h)
        t = smooth(h,754,786)
        upper_spine = smooth(h,784,831)
        weights = {'Hips':1-t,'Spine':t-upper_spine,'Spine1':upper_spine}
        finish = 'waistband' if h<=694 else 'waistExtension' if h<=731 else 'midriff'
        ring = []
        for angle in angles:
            x = rx*np.sin(angle)
            z = centre+rz*np.cos(angle)
            if abs(angle)<.35:
                d = ((x+.07*(h-766))/2.6)**2+((h-766)/4.7)**2
                z += .35*np.exp(-.35*d)-3.1*np.exp(-d)
            ring.append(((x,h,z),weights,(angle/(2*np.pi)+.5,(h-766)/128+.5)))
        previous = mesh.row(ring,finish,previous)
    # Boxy relaxed cropped tee matching the 4-view cotton reference:
    # straight-falling hem with twin-needle topstitching, soft natural drape,
    # and a distinct 1x1 ribbed crewneck collar.
    previous = None
    rows = {}
    for h,rx,rz,centre in [
            (796,76.5,56.0,-0.5),(790,79.5,58.8,-0.5),(791,80.5,59.6,-0.5),(798,80.3,59.4,-0.5),
            (799,79.9,59.1,-0.4),(800,80.2,59.3,-0.4),(801,79.8,59.0,-0.4),(804,79.8,59.2,-0.3),
            (812,79.4,59.0,0.0),(824,78.8,58.8,0.6),(836,78.4,58.8,1.2),(848,78.2,58.9,1.8),
            (858,78.2,59.0,2.2),(866,78.4,59.0,2.4),(875,78.6,58.5,2.0),(884,79.0,57.5,1.0),(896,79.5,55.2,-1.0),
            (911,80.0,52.0,-5.0),(922,80.5,48.0,-9.0),(932,79.5,44.0,-12.5),(939,76.0,40.5,-14.0),(947,64.5,36.5,-15.0),
            (950,55.0,33.8,-15.0),(951,51.5,32.8,-15.0),(952,51.2,32.6,-15.0),(953,51.6,33.4,-15.0),
            (955,50.4,33.6,-15.0),(958,47.4,32.6,-15.0),(961,44.0,30.8,-15.0),(962,42.2,29.4,-15.0),(960,40.6,28.0,-15.0)]:
        ring = []
        for sn,cs,u in ellipse(96):
            angle = 2*np.pi*u
            shoulder = smooth(h,893,950)*smooth(abs(sn)*rx,31,82)
            arm = 'Left' if sn>0 else 'Right'
            chest = smooth(h,815,890)
            # Soft, broad organic cotton drape waves near the boxy hem.
            fold = (.65*np.sin(5*angle+.012*h+.4)+.40*np.cos(8*angle-.015*h))*(1-smooth(h,804,872))
            fold += 1.35*np.sin(.14*h+abs(sn)*8+sn)*np.exp(-((h-868)/28)**2)*abs(sn)**3
            fold += .85*np.cos(10*angle+h*.032)*np.exp(-((h-824)/42)**2)*abs(sn)
            # Subtle side seam welt.
            fold += (1-smooth(h,864,900))*(.42*np.exp(-((abs(cs)-.055)/.042)**2)-.68*np.exp(-(cs/.035)**2))
            x = (rx+fold)*sn
            y = h-(24*max(cs,0)**1.85+4*max(-cs,0)**2)*smooth(h,908,958)
            y += (1.2*cs+0.55*np.sin(angle*3+.3)+0.45*np.cos(5*angle))*(1-smooth(h,798,840))
            z = centre+(rz+fold)*cs
            if h>=939:
                weights = {'Spine2':1-shoulder*.71,arm+'Shoulder':shoulder*.43,arm+'Arm':shoulder*.28}
            elif h>=862:
                weights = {'Spine2':chest-shoulder*.70,'Spine1':1-chest,
                           arm+'Shoulder':shoulder*.36,arm+'Arm':shoulder*.34}
            else:
                # 4 directional hem spring bones (front, back, left, right) blend seamlessly
                # around the circumference so the boxy cropped hem sways naturally during actions.
                hem = .66*(1-smooth(h,790,862))**1.35
                body_w = 1-hem
                weights = {'Spine1':body_w*(1-chest),'Spine2':body_w*chest}
                if hem > 1e-4:
                    if cs > 0: weights['TeeHem_F'] = hem*cs*cs
                    elif cs < 0: weights['TeeHem_B'] = hem*cs*cs
                    if sn > 0: weights['TeeHem_L'] = hem*sn*sn
                    elif sn < 0: weights['TeeHem_R'] = hem*sn*sn
            ring.append(((x,y,z),weights,body_uv(u,h)))
        finish = 'binding' if h>=953 or h<=804 else 'cotton'
        previous = mesh.row(ring,'thread' if h in (799,801,952) else finish,previous)
        rows[h] = previous
    # Stitch the neck directly to the inner ring of the ribbing. The front
    # drops farther than the nape, including when the head looks down.
    for h,rx,rz,drop,neck,head_weight in [(962,35.5,26.5,22,.18,0),(966,26,23,12,.48,0),
                                         (973,23,21,4,.8,0),(989,22,21,0,1,.36),(1012,24,24,0,1,1)]:
        weights = {'Spine2':1-neck,'Neck':neck-head_weight,'Head':head_weight}
        previous = mesh.row([((rx*s,h-drop*max(c,0)**2,-16+rz*c),weights,(u,0))
                             for s,c,u in ellipse(96)],'skin',previous)
    for side, arm in [(1,'Left'),(-1,'Right')]:
        sleeve_bone = 'TeeSleeve_' + ('L' if side > 0 else 'R')
        def section(t, radius):
            for s,c,u in ellipse(48):
                ripple = 1.05*np.cos(6*u*2*np.pi+.028*t)*np.exp(-((t-50)/26)**2) if radius>=27 else 0
                r = radius+ripple
                # Natural slight downward drape at the open cuff underside.
                droop = -2.4*max(-s,0)*smooth(t,36,82)
                x = side*(64+.83*t+.56*r*s)
                y = 925-.56*t+.83*r*s+droop
                z = -21+.07*t+r*c
                cuff = .54*smooth(t,36,80)*(.45+.55*max(0,-s))
                weights = {arm+'Arm':1-cuff,sleeve_bone:cuff} if cuff > 1e-4 else {arm+'Arm':1}
                yield (x,y,z), weights, sleeve_uv(u,t/110)
        previous = None
        # One continuous surface from inside the sleeve through the elbow.
        # Bury the final rings in the existing wrist, retaining finger weights.
        for t,r,z in [(41,20,-18),(77,19,-15),(100,17.6,-14),(120,16.7,-13.5),
                      (135,16.3,-13.5),(146,17.3,-13),(155,18.3,-12),(162,18.8,-11),
                      (170,18.8,-10),(178,18.6,-9),(188,17.9,-8),(200,16.5,-6),
                      (215,15,-4),(230,13.4,-2),(242,12.4,-.4),(250,11.5,1),
                      (257,11,2),(262,10,3),(268,9,4),(274,6.5,5)]:
            elbow, wrist = smooth(t,117,214), smooth(t,235,287)
            weights = {arm+'Arm':1-elbow,arm+'ForeArm':elbow-wrist,arm+'Hand':wrist}
            ring = [((side*(64+.83*t+.56*r*s),925-.56*t+.83*r*s,z+.94*r*c),
                     weights,(u,t/275)) for s,c,u in ellipse(48)]
            previous = mesh.row(ring,'skin',previous,side>0)
        # Cut out a six-row armhole. Trace its boundary in the same order
        # as the sleeve, starting at the front notch and going over the cap.
        mid = 24 if side>0 else 72
        opening = [rows[h] for h in (875,884,896,911,922,932,939)]
        def ix(row,col):
            return opening[row]+mid+side*col
        cut = {ix(row,col) for row in range(1,6) for col in range(-8,9)}
        kept = []
        cloth = mesh.parts['cotton']
        for i in range(0,len(cloth),2):
            if cut.isdisjoint(cloth[i]+cloth[i+1]):
                kept.extend(cloth[i:i+2])
        mesh.parts['cotton'] = kept
        loop = ([ix(i,-9) for i in range(3,6)] + [ix(6,j) for j in range(-9,9)] +
                [ix(i,9) for i in range(6,0,-1)] + [ix(0,j) for j in range(9,-9,-1)] +
                [ix(i,-9) for i in range(3)])
        seam = []
        for (s,c,u), index in zip(ellipse(48),loop):
            target = np.array([side*(66+5*s+3*s*s),910+35*s,-11+34*c-3.5*s])
            point = mix(np.array(mesh.points[index]),target,.76)
            mesh.points[index] = point
            seam.append((point,mesh.weights[index],sleeve_uv(u,0)))
        seam.append((seam[0][0],seam[0][1],sleeve_uv(1,0)))
        # Blender welds both UV charts along the armhole. Smooth natural shoulder slope,
        # easing into a relaxed slightly flared short sleeve.
        previous = mesh.row(seam,'cotton')
        for f,d,finish in [(.035,-.35,'armhole'),(.085,.32,'cotton'),(.16,.34,'cotton'),
                           (.34,0,'cotton'),(.61,0,'cotton'),(.84,0,'cotton'),(1,0,'cotton')]:
            ring = []
            for i,(s,c,u) in enumerate(ellipse(48)):
                root,w,_ = seam[i]
                end = np.array([side*(64+.83*40+.56*33.2*s),925-.56*40+.83*33.2*s,-18.2+33.2*c])
                p = mix(root,end,f)
                extra = np.array([side*(1.2+1.2*max(s,0)),1.5*s,2.0*c])
                p += 4*f*(1-f)*extra + d*np.array([side*.55,.82*s,c])
                blend = smooth(f,0,1)
                weights = {b:v*(1-blend) for b,v in w.items()}
                weights[arm+'Arm'] = weights.get(arm+'Arm',0)+blend
                ring.append((p,weights,sleeve_uv(u,f*.36)))
            previous = mesh.row(ring,finish,previous,side>0)
        for t,r in [(48,33.8),(56,34.5),(64,35.2),(70,35.8),(71.0,35.7),(71.6,35.9),(72.2,35.8),
                    (73.0,36.1),(79,36.4),(82,36.2),(82,33.6),(78,33.2)]:
            finish = 'thread' if t in (71.0,72.2) else 'binding' if t>=70 else 'cotton'
            previous = mesh.row(list(section(t,r)),finish,previous,side>0)
    mesh.save('tee',upper)


def mary_janes():
    mesh = Mesh()

    def seat(z):
        return 44-16*smooth(z,-30,52)+5*smooth(z,75,111)

    def width(c):
        return (31+3*c)*(1+.46*c*c)

    def normal(v):
        return v/max(np.linalg.norm(v),1.e-9)

    for side, foot in [(1,'Left'),(-1,'Right')]:
        def vertex(x,y,z):
            # Keep the stiff platform together. Just the toe flexes on push-off.
            toe = .32*smooth(z,35,94)
            return (side*(61+.065*(z+28)+x),y,z), {foot+'Foot':1-toe,foot+'ToeBase':toe}, (x/85+.5,(z+80)/200)

        def tube(curve, radius, material, guide, closed=False):
            previous = None
            for i in range(len(curve)+int(closed)):
                j = i%len(curve)
                a = curve[j-1 if closed else max(j-1,0)]
                b = curve[(j+1)%len(curve) if closed else min(j+1,len(curve)-1)]
                axis = normal(b-a)
                u = normal(np.cross(axis,guide))
                v = np.cross(axis,u)
                points = [vertex(*(curve[j]+radius*(c*u+s*v))) for s,c,_ in ellipse(8)]
                previous = mesh.row(points,material,previous,side<0)

        # Chunky rubber platform. Tread cut-outs run all the way across the sole,
        # including those on the disconnected heel below the arch.
        levels = [(-76,2),(-75,1),(-73,0),(-69,0),(-65,0),(-20,0),(-19,1),(-18,22),
                  (-17,24),(-15,25),(-9,24),(12,15),(16,13),(17,11),(18,1),(19,0),
                  (21,0),(90,0),(101,3),(106,5),(110,8),(111,9),(112,10)]
        for middle in [-59,-45,-31,28,42,56,70,84,97]:
            lift = max(0,(middle-90)*.27)
            levels.extend((middle+d,lift+h) for d,h in [(-3,0),(-2,7),(-1.6,7.4),(1.6,7.4),(2,7),(3,0)])
        previous = None
        for z,low in sorted(levels):
            c = (z-18)/94
            w = (width(c)+5.3)*np.sqrt(max(0,1-c*c))
            hi = seat(z)
            floor = max(low,2.7*smooth(z,90,101))
            top = w*.935
            profile = [(-.95*w,floor),(.95*w,floor),(w,floor+1),(w*.96,hi-5),
                       (top,hi-2),(top*.96,hi),(-top*.96,hi),(-top,hi-2),
                       (-w*.96,hi-5),(-w,floor+1),(-.95*w,floor)]
            previous = mesh.row([vertex(x,y,z) for x,y in profile],'rubber',previous,side<0)

        # The narrow seam above the outsole, rounded welt, and the upper all use
        # the same last. Keep the edge of the upper tucked inside the welt.
        previous = None
        for extra, rise, finish in [(1,-2,'sole'),(4,-1.7,'sole'),(5,-.4,'edge'),(4,1,'edge'),
                                     (2,1.4,'sole'),(2.9,2.7,'sole'),(3.5,5.4,'welt'),(3.1,8,'welt'),
                                     (2,9.4,'welt'),(-1,10,'welt'),(-2,8,'sole')]:
            ring = []
            for s,c,_ in ellipse(80):
                z = 18+(87+extra)*c
                ring.append(vertex((width(c)+extra)*s,seat(z)+rise,z))
            previous = mesh.row(ring,finish,previous,side<0)

        # Round patent toe and heel counter rolling inward to a low U-shaped opening.
        def last(s,c):
            z = 18+87*c
            x = width(c)*s
            bottom = np.array([x,seat(z)+8,z])
            lip_z = -2+59*c
            lip_y = np.interp(lip_z,[-61,-48,-30,-10,12,30,46,57],[96,89,80,69,61,58,60,66])
            lip = np.array([s*(23.5+1.7*c)*(1+.52*c*c),lip_y,lip_z])
            return bottom,lip
        previous = None
        for t in np.linspace(0,1,17):
            ring = []
            for s,c,_ in ellipse(80):
                bottom,lip = last(s,c)
                control = bottom+np.array([5*s,lip[1]-bottom[1]+3,5*c])
                # Keep toe volume well forward of the opening.
                p = mix(mix(bottom,control,t),mix(control,lip,t),t)
                p[2] += 4.5*max(c,0)**4*np.sin(t*np.pi)
                p[1] += 4.8*max(c,0)**5*np.sin(t*np.pi)
                ring.append(vertex(*p))
            previous = mesh.row(ring,'patent',previous,side<0)
        lip = [last(s,c)[1] for s,c,_ in list(ellipse(80))[:-1]]
        tube(lip,.85,'piping',[0,1,0],True)
        for shift,drop in [(1,0),(2,-2),(3,-10),(6,-18)]:
            ring = []
            for s,c,_ in ellipse(80):
                p = last(s,c)[1]+np.array([-s*shift,drop,-c*shift])
                ring.append(vertex(*p))
            previous = mesh.row(ring,'lining',previous,side<0)
        # Blend the instep into the same shin as the bare ankle. The back
        # of the opening follows the heel early, the vamp stays on the foot.
        # Bury the last ring inside the ankle even at full dorsiflexion.
        previous = None
        for y,w,z,length in [(45,24,1,65),(53,24,2,61),(60,23,4,55),(66,22,0,49),
                             (73,21,-8,41),(81,20,-15,34),(87,18.5,-20,28),(91,17,-24,23),(97,14,-30,16)]:
            ring = []
            for s,c,_ in ellipse(48):
                p, weights, uv = vertex(w*s,y,z+length*c)
                shin = smooth(y,67+16*smooth(c,-.65,.8),96)
                if shin>0:
                    weights[foot+'Foot'] -= shin
                    weights[foot+'Leg'] = shin
                ring.append((p,weights,uv))
            previous = mesh.row(ring,'instep',previous,side<0)

        # Wrap a bevelled, edge-stitched diagonal strap around the instep.
        def strap(t, across, out):
            a = t*np.pi/2
            start = np.array([32.5*np.sin(a),94-40*(1-np.cos(a)),8-37*(1-np.cos(a))])
            along = normal(np.array([32.5*np.cos(a),-40*np.sin(a),-37*np.sin(a)]))
            outward = normal(np.array([np.sin(a),.71*np.cos(a),.7*np.cos(a)]))
            width_axis = normal(np.cross(along,outward))
            # Lift the diagonal band across the piping before it turns into the heel.
            lift = 1.05*np.exp(-((abs(t)-.71)/.135)**2)
            return start+width_axis*across+normal(np.cross(width_axis,along))*(out+lift)
        path = np.linspace(-1,1,49)
        cross_section = [(-6.6,-1),(6.6,-1),(7,-.45),(7,.6),(6.6,1.05),
                         (5,1.15),(0,1.3),(-5,1.15),(-6.6,1.05),(-7,.6),(-7,-.45),(-6.6,-1)]
        previous = None
        for t in path:
            previous = mesh.row([vertex(*strap(t,u,v)) for u,v in cross_section],'patent',previous,side<0)
        for t in (-1,1):
            # Turn the ends into the counter to close the leather under the buckle.
            end = None
            for offset in (np.zeros(3),np.array([t*5.4,1.44,1.4])):
                row = [vertex(*(strap(t,u,v) - offset)) for u,v in cross_section]
                end = mesh.row(row,'patent',end,side*t<0)
        for edge in (-5.85,5.85):
            tube([strap(t,edge,1.16) for t in path],.25,'stitch',[0,1,0])

        # Mirror the buckle onto the outside of each shoe. The pin and rolled
        # corners are actual silver geometry seen in profile and in motion.
        centre = strap(.646,0,3.4)
        axis = normal(strap(.65,0,3.4)-strap(.64,0,3.4))
        across = normal(strap(.646,1,3.4)-centre)
        facing = normal(np.cross(across,axis))
        corners = []
        for i,(u,v) in enumerate([(1,1),(-1,1),(-1,-1),(1,-1)]):
            for a in np.linspace(i*np.pi/2,(i+1)*np.pi/2,6):
                corners.append(centre+(u*7.6+2*np.cos(a))*axis+(v*6.7+2*np.sin(a))*across)
        tube(corners,1.3,'silver',facing,True)
        tube([centre+axis*i+facing*j for i,j in [(-9.5,0),(-6,0),(-2,-.6),(0,-2.8)]],
             .92,'silver',across)
        for t in (.39,.49):
            ring = [strap(t+.011*s,c,1.32) for s,c,_ in list(ellipse(12))[:-1]]
            tube(ring,.24,'eyelet',strap(t,0,2)-strap(t,0,1),True)
    mesh.save('mary-janes',shoe)


def pleated_skirt():
    mesh = Mesh()

    def skirt_rise(angle):
        c = np.cos(angle)
        return 733 - 3.2*c - 1.2*max(c,0)**2

    def waist_ring(angle, drop, offset=0):
        s, c = np.sin(angle), np.cos(angle)
        h = skirt_rise(angle) - drop
        rx, rz, z = torso(h)
        welt = .38*(np.exp(-((drop-3.5)/1.1)**2) + np.exp(-((drop-22.5)/1.1)**2))
        ease = 2.0 + .9*smooth(drop,0,22)
        d = ease + welt + offset
        return np.array([(rx+d)*s, h, z+(rz+d)*c])

    # Fitted waistband with a rolled upper lip that tucks into the bare waist skin,
    # eliminating any hard step or shelf in front, side or back views.
    previous = None
    for drop, offset, v in [(-0.2,-1.6,0.0), (-0.4,-0.4,0.06), (0.2,0.2,0.12),
                            (3.5,0.2,0.24), (9.0,0.1,0.44), (16.0,0.15,0.68),
                            (22.5,0.35,0.90), (25.5,0.0,1.0)]:
        ring = []
        for s, c, u in ellipse(96):
            angle = 2*np.pi*u
            ring.append((waist_ring(angle, drop, offset), {'Hips': 1.0}, (u, v)))
        previous = mesh.row(ring, 'skirtBand', previous)

    # 18 crisp knife pleats, stitched flat under the waistband and flaring into
    # an A-line mini-skirt with generous thigh clearance.
    pleats = 18
    sub = 8
    cols = pleats * sub
    # Within each pleat (0..sub-1): outer face rises to crisp crease, then tucks back.
    # (radial_factor, angle_shift_in_pleats)
    pleat_profile = [
        (-0.25,  0.00),
        ( 0.05,  0.00),
        ( 0.35,  0.01),
        ( 0.68,  0.02),
        ( 1.00,  0.04),  # outer knife crest
        ( 0.15, -0.05),  # crisp under-fold return
        (-0.85, -0.08),  # inner valley
        (-0.55, -0.03),
    ]
    top_h, bot_h = 710.0, 582.0
    heights = list(np.linspace(top_h, bot_h, 24)) + [bot_h - 0.8, bot_h + 1.8]
    previous = None
    for idx, h in enumerate(heights):
        hem_turn = idx >= 24
        v = np.clip((top_h - h) / (top_h - bot_h), 0.0, 1.0)
        rx0, rz0, zc0 = torso(top_h)
        rx = (rx0 + 2.5) + 39.0*(0.24*v + 0.76*(v**0.88))
        rz = (rz0 + 3.5) + 31.0*(0.24*v + 0.76*(v**0.88))
        zc = zc0 - 7.0*v
        if idx == 24:
            rx -= 0.7; rz -= 0.7
        elif idx == 25:
            rx -= 2.4; rz -= 2.4
        amp = (0.35 + 7.2*smooth(v, 0.0, 0.36)*(0.74 + 0.26*v)) * (0.65 if idx == 25 else 1.0)
        ring = []
        for k in range(cols + 1):
            p_idx = k % sub
            dr_f, da_f = pleat_profile[p_idx]
            base_u = k / cols
            angle = 2*np.pi*(base_u + da_f * (0.25 + 0.75*v) / pleats)
            s, c = np.sin(angle), np.cos(angle)
            # Slightly higher rise in front matching waistband curve, easing to level hem.
            y = h + (skirt_rise(angle) - 733) * (1.0 - v) * 0.85
            r_add = amp * dr_f
            x = (rx + r_add) * s
            z = zc + (rz + r_add) * c
            # Directional weighting: front pleats follow the raised thighs naturally onto the lap
            # (squat/sit/run/kick), while back pleats stay smoothly anchored over the seat.
            front_f = smooth(c, -0.55, 0.55)
            leg_w = mix(0.15, 0.88, front_f) * smooth(v, mix(0.16, 0.03, front_f), mix(0.80, 0.42, front_f))
            if leg_w < 1e-4:
                weights = {'Hips': 1.0}
            else:
                side_l = smooth(x, -36.0, 36.0)
                weights = {'Hips': 1.0 - leg_w,
                           'LeftUpLeg': leg_w * side_l,
                           'RightUpLeg': leg_w * (1.0 - side_l)}
            # Encode pleat phase directly in u (0..18) so the shader gets crisp crease AO.
            uv_v = 1.0 if hem_turn else v
            ring.append(((x, y, z), weights, (k / sub, uv_v)))
        previous = mesh.row(ring, 'skirt', previous)

    # Dark inner safety shorts tucked snugly inside the pleats so low angles
    # never expose white lining and the liner never pokes through the pleats.
    for side, leg, opp in [(1,'Left','Right'),(-1,'Right','Left')]:
        previous = None
        for h, cx_l, rx_l, cz_l, rz_l in [
                (638, 51, 37, -12, 38), (656, 51, 39, -12, 41),
                (678, 50, 42, -10, 44), (704, 48, 44, -9, 46)]:
            merge = smooth(h, 646, 682)
            hip = smooth(h, 650, 700)
            ring = []
            for sn, cs, u in ellipse(32):
                if h > 670 and u > 0.5:
                    break
                x = mix(cx_l + rx_l*sn, (cx_l + rx_l)*max(sn, 0), merge)
                if h >= 678:
                    rx_t, rz_t, zc_t = torso(h)
                    ang = side * 2*np.pi*u
                    x = abs((rx_t - 4.0) * np.sin(ang))
                    z = zc_t + (rz_t - 4.0) * np.cos(ang)
                else:
                    z = cz_l + rz_l*cs
                same = mix(1.0, 0.5 + 0.5*smooth(x, 0, 28), merge)
                weights = {'Hips': hip,
                           leg+'UpLeg': (1 - hip)*same,
                           opp+'UpLeg': (1 - hip)*(1 - same)}
                ring.append(((side*x, h, z), weights, (u, (704 - h)/70)))
            previous = mesh.row(ring, 'skirtLiner', previous, side < 0)

    mesh.save('skirt', skirt_hide)


def _sample_shin_contour(side, y_plane, n=36):
    # Intersect the original bare shin triangles at y = y_plane and cast n rays
    # matching ellipse(n) ordering so the lower bare leg joins the untouched
    # original calf with exact 360-degree geometry and tangent continuity.
    m = _skin_face & ((cx * side) > 0) & (ax < 130) & (cy > y_plane - 45) & (cy < y_plane + 45)
    tris = vertices[faces[m], :3] * 1000
    segs = []
    for t in tris:
        pts = []
        for i, j in ((0, 1), (1, 2), (2, 0)):
            y0, y1 = t[i, 1], t[j, 1]
            if (y0 <= y_plane <= y1) or (y1 <= y_plane <= y0):
                if abs(y1 - y0) > 1e-6:
                    u = (y_plane - y0) / (y1 - y0)
                    pts.append((t[i, 0] + u * (t[j, 0] - t[i, 0]),
                                t[i, 2] + u * (t[j, 2] - t[i, 2])))
        if len(pts) >= 2:
            segs.append((pts[0], pts[1]))
    mids = np.array([[(a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5] for a, b in segs])
    c0 = mids.mean(0)
    ring_xz = []
    for s, c, _ in ellipse(n):
        dx = side * s
        dz = c
        best_t = None
        for (ax0, az0), (bx0, bz0) in segs:
            vx, vz = bx0 - ax0, bz0 - az0
            det = dx * (-vz) - dz * (-vx)
            if abs(det) < 1e-9:
                continue
            rx, rz = ax0 - c0[0], az0 - c0[1]
            t = (rx * (-vz) - rz * (-vx)) / det
            u = (dx * rz - dz * rx) / det
            if t > 0 and -1e-4 <= u <= 1.0 + 1e-4:
                if best_t is None or t > best_t:
                    best_t = t
        r = best_t if best_t is not None else 29.0
        ring_xz.append((c0[0] + r * dx, c0[1] + r * dz))
    return c0, np.array(ring_xz)


def bare_legs():
    mesh = Mesh()
    # Replace ONLY the removed white sock region (y = 32..292 mm), leaving 100%
    # of the original leg model above y = 279 mm completely untouched.
    # Upper stations (y = 276..292) match the exact 360-degree contour and slope
    # of the original bare shin and tuck cleanly inside it.
    stations = [
        # (y,   cx_l,  rx,   cz_l,  rz,   exact_blend, inset)
        (32,   61.0, 18.0, -17.0, 21.0,  0.00,  0.00),
        (46,   61.0, 20.4, -23.0, 23.4,  0.00,  0.00),
        (64,   61.0, 19.2, -26.8, 21.6,  0.00,  0.00),
        (84,   61.0, 17.8, -29.2, 20.2,  0.00,  0.00),
        (106,  61.2, 18.0, -30.2, 20.6,  0.00,  0.00),
        (136,  62.2, 19.8, -31.2, 22.4,  0.05,  0.00),
        (172,  63.6, 22.4, -32.6, 25.0,  0.18,  0.00),
        (212,  65.0, 25.4, -34.2, 27.8,  0.42,  0.00),
        (246,  66.0, 27.8, -36.0, 29.8,  0.72,  0.00),
        (266,  66.5, 28.8, -37.0, 30.8,  0.90, -0.15),
        (276,  66.8, 29.2, -37.5, 31.2,  1.00, -0.18),
        (281,  66.8, 29.2, -37.5, 31.2,  1.00,  0.12),
        (286,  66.8, 29.2, -37.5, 31.2,  1.00,  0.55),
        (292,  66.8, 29.2, -37.5, 31.2,  1.00,  1.40),
    ]
    # Hide ONLY the white socks and the tiny baked sock-rim shadow faces below y = 279 mm;
    # keep 100% of the original leg model above y = 279 mm and keep the loafers intact.
    bare_hide = sock_faces | ((cy > 48) & (cy < 279) & (ax < 130) & ~_loafer_face)
    ring_uv = list(ellipse(36))
    for side, leg in [(1, 'Left'), (-1, 'Right')]:
        c282, p282 = _sample_shin_contour(side, 282.0, 36)
        c294, p294 = _sample_shin_contour(side, 294.0, 36)
        slope = (p294 - p282) / 12.0
        c_slope = (c294 - c282) / 12.0
        previous = None
        for h, cx_l, rx, cz_l, rz, exact_blend, inset in stations:
            if h < 120:
                shin = smooth(h, 44, 92)
                weights = {leg+'Leg': shin, leg+'Foot': 1 - shin}
            else:
                weights = {leg+'Leg': 1.0}
            # Extrapolate exact shin contour at height h (clamped below y=276 so slope doesn't diverge).
            dh = max(h, 276.0) - 282.0
            exact_pts = p282 + slope * dh
            exact_c = c282 + c_slope * dh
            if inset != 0.0:
                d = exact_pts - exact_c
                dn = np.hypot(d[:, 0], d[:, 1]).clip(1e-6)[:, None]
                exact_pts = exact_pts - (d / dn) * inset
            ring = []
            for k, (s, c, u) in enumerate(ring_uv):
                ex_x = side * (cx_l + rx * s)
                ex_z = cz_l + rz * c
                x = mix(ex_x, float(exact_pts[k, 0]), exact_blend)
                z = mix(ex_z, float(exact_pts[k, 1]), exact_blend)
                ring.append(((x, h, z), weights, (u, (h - 32.0) / 260.0)))
            previous = mesh.row(ring, 'bareLeg', previous, side < 0)
    mesh.save('bare-legs', bare_hide)


def crew_socks():
    mesh = Mesh()
    # White ribbed crew socks for pairing with cropped jeans (y = 32..148 mm),
    # tucked safely inside the 38 mm jeans cuff with subtle knit cuff relief.
    stations = [
        (32,  61.0, 19.5, -17.0, 22.5),
        (44,  61.0, 22.2, -23.0, 25.2),
        (58,  61.0, 21.4, -26.0, 24.0),
        (74,  61.0, 19.8, -29.0, 22.2),
        (94,  61.0, 19.6, -30.0, 21.8),
        (114, 61.5, 20.6, -30.5, 22.8),
        (132, 62.0, 21.8, -31.0, 24.0),
        (146, 62.4, 22.0, -31.0, 24.2),
        (148, 62.4, 20.2, -31.0, 22.4),
    ]
    for side, leg in [(1,'Left'),(-1,'Right')]:
        previous = None
        for h, cx_l, rx, cz_l, rz in stations:
            shin = smooth(h, 44, 92)
            weights = {leg+'Leg': shin, leg+'Foot': 1 - shin}
            ring = [((side*(cx_l + rx*s), h, cz_l + rz*c), weights, (u, (h - 32)/116))
                    for s, c, u in ellipse(36)]
            previous = mesh.row(ring, 'sockRib', previous, side < 0)
    mesh.save('socks', np.zeros(len(faces), dtype=bool))


jeans()
tee()
mary_janes()
pleated_skirt()
bare_legs()
crew_socks()
blender.save(project)
