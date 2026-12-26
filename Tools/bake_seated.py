"""Rebuild with Blender Python: python Tools/bake_seated.py Build/ShiomiOtoha.app/Contents/Resources
The normal app build only needs the standard library to install the baked clip.
"""
import hashlib
import json
import plistlib
import sys
import zlib
from math import sqrt, radians, sin, tau
from pathlib import Path

resource = Path(sys.argv[1])
asset = Path(__file__).resolve().parents[1] / 'Resources' / 'SideSit.zlib'
rig = json.loads((resource / 'pet.json').read_bytes())
bones = rig['bones']
clip = next(c for c in rig['clips'] if c['name'] == 'SideSit')
size = clip['frames'] * len(bones) * 40
offset = clip['offset'] * 4
# Require the same hierarchy and bind transforms, allowing for rounding at import.
signature = [(j['name'], j['parent'], [round(x * 10000) for x in j['rest']]) for j in bones]
key = hashlib.sha256(json.dumps(signature).encode()).digest()
if '--install' in sys.argv:
    # All corrections use the vertex order of the bundled trousers.
    # Refuse an incomplete build instead of silently dropping hip support.
    clothing = resource/'Clothing'
    for cut in ('jeans', 'joggers'):
        pattern = plistlib.loads((clothing/(cut+'.mesh')).read_bytes())
        count = len(pattern['vertices'])//32
        for part, stride in [('pelvis', 16), ('seat', 24), ('rise', 1), ('squat', 20)]:
            name = f'{cut}-{part}.bin'
            if not count or (clothing/name).stat().st_size != count*stride:
                raise ValueError(f'{name} does not match {cut}.mesh')
    data = zlib.decompress(asset.read_bytes())
    motion = resource / 'motion.bin'
    if data[:32] != key or len(data) != size+32 or motion.stat().st_size < offset+size:
        raise ValueError('SideSit rig mismatch. Rebuild with Blender Python.')
    with motion.open('r+b') as f:
        f.seek(offset)
        (resource / 'SideSit-skirt.bin').write_bytes(f.read(size))
        f.seek(offset)
        f.write(data[32:])
    sys.exit(0)

import bpy
import numpy as np
from mathutils import Matrix, Quaternion, Vector
from mathutils.bvhtree import BVHTree

names = [b['name'].split(':')[-1] for b in bones]
index = {n:i for i,n in enumerate(names)}
bind = [Matrix(np.reshape(b['inverse'],(4,4)).T.tolist()).inverted() for b in bones]
rest = {n:m.translation for n,m in zip(names,bind)}
base = np.array([b['rest'] for b in bones],dtype='<f4')
x_axis = Vector((1,0,0))
y_axis = Vector((0,1,0))

def pitch(a):
    return Quaternion(x_axis,radians(a))

def yaw(a):
    return Quaternion(y_axis,radians(a))

def frame(axis, lateral):
    a = Vector(axis).normalized()
    c = a.cross(Vector(lateral)).normalized()
    return Matrix((a,c.cross(a),c)).transposed().to_quaternion()

def along(bone, child, direction, lateral=x_axis, across=x_axis):
    """Preserve the limb's twist axis, including at a tightly flexed knee."""
    return frame(direction,lateral) @ frame(rest[child]-rest[bone],across).inverted()

def pose_at(phase):
    pose = base.copy()
    world = []
    breath = sin(phase*2) + .16*sin(phase*4-.3)
    hips = Vector((0,.405,.030))
    pose[0,:3] = hips
    delta = dict(Hips=pitch(-15), Spine=pitch(-10), Spine1=pitch(-7-.65*breath),
                 Spine2=pitch(-4-.85*breath), Neck=pitch(8+.4*breath),
                 Head=yaw(1.8*sin(phase)) @ pitch(.65*sin(phase*2-.65)))
    # Right leg bears the weight. Solve its knee height backwards from a level sole.
    thigh = rest['RightLeg']-rest['RightUpLeg']
    calf = rest['RightFoot']-rest['RightLeg']
    joint = hips+delta['Hips']@(rest['RightUpLeg']-rest['Hips'])
    dy = sqrt(calf.length_squared-.040**2-.041**2)
    rise = rest['RightFoot'].y+dy-joint.y
    delta['RightUpLeg'] = along('RightUpLeg','RightLeg',(.092,rise,sqrt(thigh.length_squared-rise**2-.092**2)))
    delta['RightLeg'] = along('RightLeg','RightFoot',(.040,-dy,.041))
    delta['RightFoot'] = yaw(3)
    delta['LeftUpLeg'] = along('LeftUpLeg','LeftLeg',(-.088,.149,.256))
    delta['LeftLeg'] = along('LeftLeg','LeftFoot',(-.073,-.292,.146))
    delta['LeftFoot'] = yaw(-6) @ pitch(-12+1.3*sin(phase*3))
    anchors = {}
    for side,s in [('Left',1),('Right',-1)]:
        arm,elbow,hand = [side+k for k in ('Arm','ForeArm','Hand')]
        delta[side+'Shoulder'] = Quaternion((0,0,1),radians(s*10)) @ yaw(-s*10) @ pitch(-4)
        # Fold the hands across the lap, tucked behind the high thigh.
        # Offset their resting heights so the upper palm can bridge the other.
        if side == 'Left':
            wrist,pole = (.0175,.4641,.0936), (.1162,.4603,.0459)
            fingers, thumb = (-.8997,.0735,.2492), (-.881,.0269,-.5586)
        else:
            wrist,pole = (-.06345,.44365,.09867), (-.1106,.4500,-.0006)
            fingers, thumb = (-.1682,-.0797,.9203), (.5066,.8429,-.0524)
        anchors[arm] = (elbow, hand, Vector(wrist), Vector(pole), s)
        cross = rest[hand+'Index1']-rest[hand+'Pinky1']
        delta[hand] = along(hand,hand+'Middle1',fingers,thumb,cross)
        # Rest the thumb against the slightly curled index instead of splaying it.
        thumb_joint = hand+'Thumb1'
        span = rest[hand+'Thumb4']-rest[thumb_joint]
        folded = span.lerp(rest[hand+'Index3']-rest[thumb_joint],.5)
        delta[thumb_joint] = delta[hand] @ span.rotation_difference(folded)
        for digit in ('Index','Middle','Ring','Pinky'):
            turn = delta[hand]
            for k,angle in enumerate((3,10,7) if s>0 else (13,24,16),1):
                turn = Quaternion(turn@cross.normalized(),radians(-s*angle)) @ turn
                delta[hand+digit+str(k)] = turn
    for i,(b,n) in enumerate(zip(bones,names)):
        parent = b['parent']
        parent_world = world[parent] if parent>=0 else Matrix.Identity(4)
        local = pose[i]
        if n in anchors:
            # Two-bone IK: the torso can breathe without pulling the fingers
            # through the denim. Use the measured elbow to fix the bend plane.
            elbow,hand,wrist,pole,s = anchors[n]
            shoulder = parent_world @ Vector(local[:3])
            axis = wrist-shoulder
            length = axis.length
            axis.normalize()
            a = (rest[elbow]-rest[n]).length
            b_len = (rest[hand]-rest[elbow]).length
            reach = (a*a-b_len*b_len+length*length)/(2*length)
            centre = shoulder+axis*reach
            normal = pole-centre
            bend = (normal-axis*normal.dot(axis)).normalized()
            joint = centre+bend*sqrt(a*a-reach*reach)
            delta[n] = along(n,elbow,joint-shoulder,(0,0,1),(0,0,1))
            delta[elbow] = along(elbow,hand,wrist-joint,(-s,.65,-.6),(0,0,1))
        if n.startswith('Skirt'):
            # Fan the hem across the lap and under the thighs. Keep the
            # waistband on the pelvis instead of stretching it to the knee.
            if n.startswith('SkirtFollow'):
                shift, angle, scale = (0,.032,.047), -102, (.0114,.0125,.010)
            elif n.endswith('Leg'):
                shift, angle, scale = (0,-.002,-.002), -90, (.0114,.012,.0092)
            else:
                shift, angle, scale = (0,-.006,.002), -18, (.0114,.006,.010)
            rot = pitch(angle) @ bind[i].to_quaternion()
            target = Matrix.LocRotScale(hips+Vector(shift),rot,Vector(scale))
            t,q,scale = (parent_world.inverted()@target).decompose()
            local[:3],local[7:] = t,scale
        elif n in delta:
            q = parent_world.to_quaternion().inverted() @ delta[n] @ bind[i].to_quaternion()
        else:
            q = Quaternion((local[6],*local[3:6]))
            if n=='Seat_Prop':
                local[2] = .027
                local[8] = .322/.30304974
            if n=='Coin_Prop':
                local[7:] = 1e-7
        q.normalize()
        if q.dot(Quaternion((base[i,6],*base[i,3:6])))<0:
            q.negate()
        local[3:7] = (q.x,q.y,q.z,q.w)
        world.append(parent_world @ Matrix.LocRotScale(Vector(local[:3]),q,Vector(local[7:])))
    return pose,world

frames = np.stack([pose_at(tau*f/(clip['frames']-1))[0] for f in range(clip['frames'])])
assert frames.nbytes == size and np.isfinite(frames).all()
print('Blender',bpy.app.version_string,asset,frames.shape)


def wrap_pockets(points, src, faces, ids):
    """Slide the cloth over the posed hips without changing UVs or the belt.
    The upper leg panels have 32 intervals from the fly to the back seam.
    Re-sample that surface toward the rear where a straight-leg cut bunches up.
    """
    denim = np.unique(faces)
    uv = src[denim,6:8].astype(float)
    u = np.rint(((uv[:,0]*1024)%512-.5)*64/511).astype(int)
    h = np.rint(750-635*uv[:,1]).astype(int)
    panel = (uv[:,0]>.5)&(u<=32)&(h>=520)&(h<=722)
    rows, r = np.unique(h[panel],return_inverse=True)
    grid = np.full((len(rows),33),-1)
    grid[r.ravel(),u[panel]] = ids[denim[panel]]
    assert (grid>=0).all()
    # The outseam follows a rounded path from the thigh up toward
    # the waist. The adjacent pocket travels underneath the seat.
    s,t = np.meshgrid(np.arange(33)/32,rows)
    surface = points[grid]
    patch = surface.copy()
    # side view guides, in mm: row, outer seam Y/Z, pocket Y/Z
    guide = np.array([
        (520,479,195,460,208),(550,465,166,431,180),
        (570,450,142,417,149),(590,431,117,394,120),
        (610,411,93,369,89),(625,396,74,352,64),
        (640,383,55,343,39),(655,377,40,342,21),
        (667,376,31,345,10),(680,379,25,351,5),
        (694,385,24,360,4),(706,392,28,373,7),
        (717,399,34,389,11),(722,402,35,395,12)])
    # Fit two continuous rails across the side panel, tapering
    # into the fly, back seam and the original waistband.
    along = np.clip((t-520)/45,0,1)*np.clip((722-t)/18,0,1)
    for k in (1,2):
        seam = .001*np.interp(rows,guide[:,0],guide[:,k])-surface[:,16,k]
        pocket = .001*np.interp(rows,guide[:,0],guide[:,k+2])-surface[:,21,k]
        shift = np.stack([np.interp(s[0],[0,.22,.50,.65625,.86,1],
                          [0,0,d,e,e*.25,0]) for d,e in zip(seam,pocket)])
        patch[:,:,k] += along*shift
    patch[:,:,0] += .006*along*np.sin(s*np.pi)**3
    # Relax the panel between its fixed borders, retaining
    # a rounded silhouette under the back yoke.
    for _ in range(6):
        patch[1:-1,1:-1] = (.52*patch[1:-1,1:-1]+.12*(
            patch[:-2,1:-1]+patch[2:,1:-1]+patch[1:-1,:-2]+patch[1:-1,2:]))
    points[grid[1:-1,1:-1]] = patch[1:-1,1:-1]


def ease(v):
    t = np.clip(v,0,1)
    return t*t*(3-2*t)


def fit_lap(points, src, faces, ids):
    """Shape the inside bend, then compress both thighs at their shared contact."""
    denim = np.unique(faces)
    uv = src[denim,6:8].astype(float)
    row = np.rint(750-635*uv[:,1])
    take = (row >= 295) & (row < 615)
    idx = ids[denim[take]]
    raised = uv[take,0] > .5
    h = row[take]
    angle = tau*((uv[take,0]*1024)%512-.5)/511
    front = .5+.5*np.cos(angle)
    lap = points[idx]*1000

    # Stations along the pattern, in mm. The back of the knee rolls
    # into the underside of the thigh. Its outer face stays taut from
    # the kneecap to the fold below the forearm.
    stations = np.array([
        # row, inner drop, inner depth, front lift
        (295,0,0,0),(322,1,0,0),(349,4,2,0),(367,8,3,0),
        (385,13,3,0),(403,16,3,0),(421,18,3,0),(439,19,3,-1),
        (457,21,3,-3),(475,24,4,-6),(493,26,4,-9),(511,28,5,-11),
        (529,30,5,-12),(547,30,4,-8),(565,29,3,-3),(574,27,2,2),
        (583,23,0,6),(592,17,0,8),(601,10,0,6),(610,3,0,2),(615,0,0,0)])
    drop, forward, lift = (np.interp(h,stations[:,0],s) for s in stations.T[1:])
    back = (1-front)**1.35
    lap[:,1] += raised*(lift*front - drop*back)
    lap[:,2] += raised*forward*back
    # Let the fabric move toward the outside of each leg as the legs
    # cross. Bring the foremost part of the thigh in front of the palm.
    side = np.where(raised,1.,-1.)
    spread = np.exp(-((h-540)/61)**2)*ease((615-h)/40)
    lap[:,0] += side*spread*(14-5*np.sin(angle))
    # Contact plane changes from vertical at the rise to nearly
    # horizontal at the knees. Soft compression preserves the round
    # leading edges of both panels without interleaving their triangles.
    x,y,z = lap.T
    slope = 2.05*ease((z-135)/113)
    centre = np.interp(z,[120,150,170,190,210,230,250,290],
                          [375,387,396,405,418,434,452,480])
    norm = np.sqrt(1+slope*slope)
    distance = side*(x+slope*(y-centre))/norm
    gap = 1.25*ease((615-h)/12)
    push = np.logaddexp(0,(gap-distance)/3)*3
    push *= side*ease((615-h)/5)*ease((h-410)/30)/norm
    lap[:,0] += push
    lap[:,1] += slope*push
    # Spread the last few compressed rows around a rounded knee crease.
    # Offset the entire inside panel along two smooth rails, not just the
    # silhouette vertex: oblique angles must show the same turn.
    crease = np.array([
        (331,445,280),(349,456,277),(358,460,276),(367,462,275.6),
        (376,463.6,275),(385,464.6,274.3),(394,465,273.3),(403,465,272),
        (412,465,271),(421,465,269.5),(430,464,267),(439,462,263.6),
        (448,459,259.5),(457,455,255),(475,442,244),(493,427,230)])
    inside = raised & (np.abs(angle-np.pi)<.001)
    bend = raised*back*ease((h-322)/22)*ease((490-h)/30)
    for k in (1,2):
        shift = np.interp(h,crease[:,0],crease[:,k])-np.interp(h,h[inside],lap[inside,k])
        lap[:,k] += bend*shift
    points[idx] = lap*.001

    # Route the fly over the lap. In a tight hip bend the front rows
    # would otherwise double back through the waistband.
    take = (row>=574)&(row<=717)
    idx = ids[denim[take]]
    h = row[take]
    x,y,z = points[idx].T*1000
    front = np.cos(tau*((uv[take,0]*1024)%512-.5)/511)
    pin = np.interp(h,[574,592,610,625,635,645,655,667,680,694,706,717],
                     [122,109,103,102,101,100,98,94,90,91,94,93])
    radius = pin-.0032*x*x
    relief = np.logaddexp(0,(radius-z)*.5)*2
    weight = ease((h-574)/27)*ease((717-h)/27)*ease((front-.13)/.4)
    points[idx,2] += .001*weight*relief


def fit_seated_fold(points, src, faces, ids):
    """Round the compressed turn from the raised thigh to the inside of
    the front pocket. Keep the outer seam, belt, fly and opposite leg fixed."""
    denim = np.unique(faces)
    uv = src[denim,6:8].astype(float)
    col = np.rint(((uv[:,0]*1024)%512-.5)*64/511).astype(int)
    row = np.rint(750-635*uv[:,1]).astype(int)
    patch = (uv[:,0]>.5) & (col>0) & (col<16) & (row>=574) & (row<=722)
    rows, r = np.unique(row[patch],return_inverse=True)
    grid = np.full((len(rows),15),-1)
    grid[r.ravel(),col[patch]-1] = ids[denim[patch]]
    assert (grid>=0).all()
    q = points[grid]
    # One set of bend rails across the hip. Do not let the hem of the
    # pocket fall below the surface of the lap when seen from behind.
    s = np.arange(1,16)[None,:]
    t = (rows[:,None]-574)/148
    u = 1-t
    mask = ease(s/5)*ease((16-s)/6)
    y = u*u*q[0,:,1]+2*u*t*(q[-1,:,1]+.004)+t*t*q[-1,:,1]
    z = u**3*q[0,:,2]+3*u*u*t*(q[0,:,2]-.044)+3*u*t*t*(q[-1,:,2]+.009)+t**3*q[-1,:,2]
    q[:,:,1] += (y-q[:,:,1])*mask
    q[:,:,2] += (z-q[:,:,2])*mask
    points[grid] = q


def refine_seated_legs(points, src, faces, ids):
    """Restore the unloaded outseams and ease the compressed back of each knee."""
    denim = np.unique(faces)
    uv = src[denim,6:8].astype(float)
    col = np.rint(((uv[:,0]*1024)%512-.5)*64/511).astype(int)
    row = np.rint(750-635*uv[:,1]).astype(int)
    for raised in (False, True):
        panel = ((uv[:,0]>.5)==raised) & (row>=295) & (row<=610) & (col<64)
        rows, r = np.unique(row[panel],return_inverse=True)
        grid = np.full((len(rows),64),-1)
        grid[r.ravel(),col[panel]] = ids[denim[panel]]
        assert (grid>=0).all()
        q = points[grid]
        h = rows[:,None]
        angle = np.arange(64)*tau/64
        # Leave the contact side and the fly fixed. Restore fullness
        # through the free outer panel without offsetting its stitch line
        # in the side projection. The supporting thigh also bears the lap.
        outside = np.maximum(0,np.sin(angle))**1.4
        width = ease((h-448)/104)*ease((610-h)/50)
        q[:,:,0] += (.007 if raised else -.010)*width*outside
        back = .5-.5*np.cos(angle)
        if not raised:
            # Keep the front quarter panel clear of the resting palm.
            palm = np.maximum(0,np.cos(angle-.89))**5
            q[:,:,0] += .006*width*palm
            q[:,:,1] -= width*(.006*back**3+.003*palm)
        # Work along the fabric first. Round the short turn behind the
        # knee without taking volume out of the kneecap. A lighter pass
        # around the leg eases the ends of the compressed contact patch.
        fold = ease((h-313)/56)*ease((502-h)/60)*back**1.65
        for _ in range(20):
            q[1:-1] += (.24*fold[1:-1,:,None])*(q[:-2]+q[2:]-2*q[1:-1])
        for _ in range(5):
            q += (.13*fold[:,:,None])*(np.roll(q,1,1)+np.roll(q,-1,1)-2*q)
        points[grid] = q


def seated_denim(world):
    """Sculpt the loaded seat and bent knees, then convert back to bind space."""
    folder = asset.parent/'Clothing'
    pattern = plistlib.loads((folder/'jeans.mesh').read_bytes())
    src = np.frombuffer(pattern['vertices'],'<f4').reshape(-1,8)
    joints = np.array([index[k] for k in pattern['bones']])[np.frombuffer(pattern['joints'],'<u2').reshape(-1,4)]
    w = np.frombuffer(pattern['weights'],'<f4').reshape(-1,4)
    transforms = np.array([m@b.inverted() for m,b in zip(world,bind)])
    skin = np.einsum('ij,ijab->iab',w,transforms[joints])
    faces = np.frombuffer(next(p['indices'] for p in pattern['parts'] if p['finish']=='denim'),'<u4').reshape(-1,3)
    # Weld panel seams for a smooth surface. The belt and metalwork
    # share a separate tilt, and the ankles keep their original cut.
    _,v,ids = np.unique(np.round(src[:,:3],6),axis=0,return_index=True,return_inverse=True)
    ids = ids.ravel()
    xyz = src[v,:3].astype(float)
    points = np.einsum('iab,ib->ia',skin[v,:3],np.column_stack((xyz,np.ones(len(v)))))
    x,h,z = xyz.T
    knee = np.exp(-((h-.396)/.049)**2)
    hip = np.exp(-((h-.640)/.054)**2)
    influence = np.clip((.714-h)/.037,0,1) * np.clip((h-.300)/.020,0,1)
    cloth = np.isin(np.arange(len(v)),ids[faces].ravel())
    influence *= cloth
    knee *= influence
    hip *= influence
    original = points.copy()
    # Preserve the outer radius of the kneecap in deep flexion.
    front = np.clip((z+.017)/.040,0,1)
    points[:,1] += .009*knee*front
    points[:,2] += .009*knee*front
    # Fill the inside angle instead of allowing a sharp fold at the tendon.
    inner = np.clip((-.012-z)/.043,0,1)*knee
    points[:,1] -= .011*inner
    points[:,2] -= np.where(x<0,.014,.006)*inner
    # Let the rear pocket turn around the seat instead of folding into
    # the side seam. Compress the underside against the wooden surface.
    side = np.clip((np.abs(x)-.056)/.045,0,1)
    points[:,0] -= np.sign(x)*.009*side*hip
    points[:,1] -= hip*(.010+.005*side)
    points[:,2] -= .005*side*hip
    a,b,c = ids[faces].T
    i,j = np.concatenate((a,b,c,b,c,a)),np.concatenate((b,c,a,a,b,c))
    count = np.maximum(1,np.bincount(i,minlength=len(v)))[:,None]
    strength = (.55*knee+(.27+.41*np.clip((z+.06)/.05,0,1))*hip)[:,None]
    def relax(strength, steps):
        for _ in range(steps):
            mean = np.column_stack([np.bincount(i,weights=points[j,k],minlength=len(v)) for k in range(3)])/count
            points[:] += strength*(mean-points)
    relax(strength,26)
    wrap_pockets(points,src,faces,ids)
    # Ease the front fold where the wrist meets the thigh.
    fold = np.exp(-((h-.579)/.036)**2)*np.clip((z+.003)/.046,0,1)
    points[:,1] -= .016*fold
    points[:,2] += .011*fold
    # Ease the outside of the lap back toward the fly. Keep the inner
    # panel clear of the hands and taper the tuck before the side seam.
    tuck = np.exp(-((h-.601)/.027)**2)*np.clip((x-.018)/.035,0,1)
    tuck *= np.clip((z+.002)/.029,0,1)*np.clip((.451-points[:,1])/.013,0,1)
    points[:,2] -= .026*tuck
    fit_lap(points,src,faces,ids)
    # Tilt the complete band, including hardware, and feather down into
    # the pelvis. The lining still overlaps the exposed waist at the back.
    band = np.clip((h-.672)/.052,0,1)
    band = band*band*(3-2*band)
    depth = np.clip((points[:,2]-.030)/.056,-1,1)
    points[:,1] += band*(.013+.010*depth-.004*depth**2)
    # Draw in the side above the hip, and keep the fly against the abdomen.
    points[:,0] -= np.sign(x)*.004*side*np.exp(-((h-.695)/.024)**2)
    points[:,2] -= .005*band*np.maximum(0,depth)**2
    # Relax the compressed fold between the fly and pocket, locking
    # the band and the outside seam so the fold cannot turn inside out.
    row = np.rint(750-635*src[v,7])
    panel = np.cos(tau*((src[v,6]*1024)%512-.5)/511)
    patch = ease((row-575)/35)*ease((724-row)/30)*ease((panel+.1)/.55)
    patch *= cloth
    relax(.63*patch[:,None],18)
    # Roll the forward cloth under the wrist. The inside of this fold
    # is anchored at the fly while the outer lip runs up the thigh.
    lip = np.exp(-((row-607)/21)**2-((points[:,0]-.044)/.021)**2)
    lip *= cloth*ease((panel-.15)/.53)*ease((row-565)/15)*ease((650-row)/19)
    points[:,1] += .008*lip
    wrap = lip*np.exp(-((row-608)/9)**2)
    points[:,1] += .0015*wrap
    points[:,2] -= .013*lip+.007*wrap
    fit_seated_fold(points,src,faces,ids)
    refine_seated_legs(points,src,faces,ids)
    # Round the edges of the seated contact patch.
    underside = np.clip((-z-.025)/.037,0,1)
    points[:,1] -= .010*hip*underside
    d = points[:,1]-.3215
    contact = influence*np.clip((h-.53)/.03,0,1)
    points[:,1] += (np.sqrt(d*d+.002**2)-d)*.5*contact
    lowest = points[(h>.56)&(influence>.98),1].min()
    print('Seat contact',round(lowest*1000,2),'mm')
    assert .320 <= lowest <= .323
    assert np.max(np.abs((points-original)[h<.29])) < 1e-6
    # Test the welded panels in posed space. Exclude triangles that
    # intentionally meet at the inseam, waistband or another shared edge.
    triangles = ids[faces]
    tree = BVHTree.FromPolygons(points.tolist(),triangles.tolist(),all_triangles=True)
    overlaps = [(i,j) for i,j in tree.overlap(tree)
                if i<j and not (triangles[i,:,None]==triangles[j]).any()]
    if overlaps:
        raise ValueError(f'Crossing denim panels: {len(overlaps)} pairs, first {overlaps[0]}')
    print('Seated denim:',len(triangles),'triangles, no crossings')
    delta = points-original
    # Recalculate posed normals, then undo the same blended skin matrix
    # used by the renderer. Feather into the authored normals at the edges.
    normal = np.cross(points[b]-points[a],points[c]-points[a])
    normals = np.zeros_like(points)
    for corner in (a,b,c):
        np.add.at(normals,corner,normal)
    inv = np.linalg.inv(skin[:,:3,:3])
    posed = np.einsum('iab,ib->ia',inv,normals[ids])
    posed /= np.maximum(np.linalg.norm(posed,axis=1,keepdims=True),1e-10)
    flip = (posed*src[:,3:6]).sum(axis=1)<0
    posed[flip] *= -1
    target = src[:,:6].copy()
    target[:,:3] += np.einsum('iab,ib->ia',inv,delta[ids])
    fabric = np.isin(np.arange(len(ids)),faces)
    factor = np.clip((knee+hip)[ids]*3+band[ids]*fabric,0,1)
    factor[fabric & (src[:,1]>.312) & (src[:,1]<.615)] = 1
    target[:,3:6] += (posed-src[:,3:6])*factor[:,None]
    assert np.isfinite(target).all() and np.max(np.abs(target[:,:3]-src[:,:3])) < .080
    (folder/'jeans-seat.bin').write_bytes(target.astype('<f4').tobytes())
    if '--project' in sys.argv:
        # Posed positions and the existing UVs, in triangle order.
        atlas = np.column_stack((points[ids]*1000,src[:,6:8]))
        Path(sys.argv[sys.argv.index('--project')+1]).write_bytes(atlas[faces].astype('<f4').tobytes())

seated_denim(pose_at(0)[1])
asset.write_bytes(zlib.compress(key + frames.tobytes(),9))
