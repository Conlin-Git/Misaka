"""Extract the Hunyuan leggings, then bind only this garment to Otoha.

Coordinates are Y-up, front +Z, millimetres until serialization. Keep the
source back depth. Join to the existing waist and ankle pieces in the
reference outfit's standing pose. Requires NumPy and Blender 4.5 bpy.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import struct
import subprocess
import tempfile

import numpy as np


def components(faces, count):
    """Connected components, including triangles that meet on UV seams."""
    group = np.arange(count)
    while True:
        ids = group[faces]
        parent = ids.min(1)
        if np.all(ids.max(1) == parent):
            return group
        for col in ids.T:
            np.minimum.at(group, col, parent)
        while not np.array_equal(group[group], group):
            group = group[group]


def read_scan(path, atlas):
    source = path.read_bytes()
    # Face cuts, hand landmarks and the embedded albedo refer to this scan only.
    if hashlib.sha256(source).hexdigest() != '2786818649602f4818befd2aa1e0756e61154c820c74d52f8d2ac9479674c059':
        raise ValueError('Expected the 1,999,438 triangle sport GLB')
    size = struct.unpack_from('<I', source, 12)[0]
    views = json.loads(source[20:20+size])['bufferViews']

    def data(i):
        start = 28+size+views[i]['byteOffset']
        return memoryview(source)[start:start+views[i]['byteLength']]

    faces = np.frombuffer(data(0), '<u4').reshape(-1, 3)
    points = np.frombuffer(data(1), '<f4').reshape(-1, 3)*1000
    uv = np.frombuffer(data(2), '<f4').reshape(-1, 2)
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)/'base.jpg'
        base.write_bytes(data(4))
        subprocess.run(['sips', '-Z', '4096', '-s', 'formatOptions', '94', str(base),
                        '--out', str(atlas)], check=True)
    return points, faces, uv


def source_mesh(path, folder):
    points, faces, uv = read_scan(path, folder/'yoga.jpg')
    import bpy
    image = bpy.data.images.load(str(folder/'yoga.jpg'))
    pixels = np.empty(4096*4096*4, np.float32)
    image.pixels.foreach_get(pixels)
    red = pixels.reshape(4096, 4096, 4)[::-1, :, 0]
    colors = red[(4096*uv[:, 1]).astype(int), (4096*uv[:, 0]).astype(int)]
    bpy.data.images.remove(image)

    # Discard the face and keep the largest component below the chin. This
    # removes the ponytail extending behind the collar, including loose strands.
    p, first, weld = np.unique(points, axis=0, return_index=True, return_inverse=True)
    ids = weld.ravel()[faces]
    below = (p[:, 1] < 1013)[ids].all(1)
    group = components(ids[below], len(p))
    body = below & (group[ids[:, 0]] == np.bincount(group).argmax())
    t = ids[body]
    loops = uv[faces[body]]

    # In the scan the tips, the base of each thumb and the wristband are
    # fused to the pants. Split the bridges using the albedo and the side
    # profile. Only the connected regions reaching each wrist are hands.
    x, y, z = p.T
    x = abs(x)
    band = (y > 494) & (y < 735)
    skin = (colors[first] > .58) & (x > 93) & (z > -20)
    watch = (p[:, 0] > 0) & (y > 613) & (y < 644) & (z > -7) & (z < 39) & (colors[first] < .26)
    seed = band & (skin | watch | (x > 114))
    local = components(t[seed[t].all(1)], len(p))
    arms = np.isin(local, np.argsort(np.bincount(local))[-2:])
    # Remove mixed triangles only at contact patches, never at the top of the band.
    keep = ~((y[t].max(1) < 690) & (arms[t].any(1) != arms[t].all(1)))
    t, loops = t[keep], loops[keep]
    group = components(t, len(p))
    main = group[t[:, 0]] == np.bincount(group).argmax()
    indices, remap = np.unique(t[main], return_inverse=True)
    return p[indices], remap.reshape(-1, 3), loops[main]


def reduce_scan(source, folder):
    return decimate(*source_mesh(source, folder), ratio=.078)


def decimate(p, t, uv, ratio):
    """Reduce welded geometry with independent per-corner texture coordinates."""
    import bpy
    print('Scan', len(p), len(t), flush=True)
    mesh = bpy.data.meshes.new('Scan')
    mesh.vertices.add(len(p))
    mesh.vertices.foreach_set('co', (p/1000).astype('f').ravel())
    mesh.loops.add(t.size)
    mesh.loops.foreach_set('vertex_index', t.astype('i').ravel())
    mesh.polygons.add(len(t))
    mesh.polygons.foreach_set('loop_start', np.arange(0, t.size, 3, dtype='i'))
    mesh.update(calc_edges=True)
    mesh.uv_layers.new(name='Atlas').data.foreach_set('uv', uv.ravel())
    obj = bpy.data.objects.new('Body', mesh)
    bpy.context.collection.objects.link(obj)
    bpy.context.view_layer.objects.active = obj
    mod = obj.modifiers.new('Runtime', 'DECIMATE')
    mod.ratio = ratio
    mod.use_collapse_triangulate = True
    bpy.ops.object.modifier_apply(modifier=mod.name)
    mesh = obj.data
    points = np.empty((len(mesh.vertices), 3), 'f')
    mesh.vertices.foreach_get('co', points.ravel())
    faces = np.empty((len(mesh.polygons), 3), 'i')
    mesh.loops.foreach_get('vertex_index', faces.ravel())
    uv = np.empty((len(mesh.loops), 2), 'f')
    mesh.uv_layers.active.data.foreach_get('uv', uv.ravel())
    print('Reduced', len(points), len(faces), flush=True)
    return dict(points=points.astype(float)*1000, faces=faces, uv=uv.reshape(-1, 3, 2))


def smooth(a, b, x):
    v = np.clip((x-a)/(b-a), 0., 1.)
    return v*v*(3-2*v)


def arms_below(p, t, limit):
    groups = components(t[(p[:, 1][t] < limit).all(1)], len(p))
    largest = np.argsort(np.bincount(groups))[-3:]
    hands = np.isin(groups, largest[:2])
    if p[hands, 1].min() < 500 or p[hands, 1].min() > 520:
        raise ValueError('Check palm to thigh separation')
    return hands


def seal_contacts(points, faces, uv):
    # Boundary rings have opposite winding to the missing patches. Close
    # only contacts near the thighs, leaving other cuts for isolation.
    edges = np.vstack([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]])
    _, idx, count = np.unique(np.sort(edges, axis=1), axis=0, return_index=True, return_counts=True)
    border = edges[idx[count == 1]]
    hands = arms_below(points, faces, 830)
    group = components(border[:, [0, 1, 1]], len(points))
    caps, patches, centers = [], [], []
    for island in np.unique(group[border[:, 0]]):
        rim = border[group[border[:, 0]] == island]
        i = rim[0, 0]
        pos = points[rim[:, 0]].mean(0)
        if pos[1] > 1000:
            continue
        if not 505 < pos[1] < 645:
            raise ValueError('Unexpected open surface')
        # Interior patch, little to no direct light.
        sample = [109, 629, 15] if pos[1] > 615 else [112, 579, 31]
        if not hands[i]:
            sample = [105, 571, -13]
        near = np.argmin(np.linalg.norm(points-sample, axis=1))
        color = uv[faces == near][0]
        pos[0] += np.sign(pos[0])*(-1.2 if hands[i] else 1)
        caps.append(np.column_stack((rim[:, ::-1], np.full(len(rim), len(points)+len(centers)))))
        patches.append(np.tile(color, (len(rim), 3, 1)))
        centers.append(pos)
    return np.vstack([points, centers]), np.vstack([faces, *caps]), np.vstack([uv, *patches])


def diffuse(values, faces, mask, steps, rate=.5):
    """Bounded averaging across mesh edges, never across an air gap."""
    a = faces.ravel()
    b = faces[:, [1, 2, 0]].ravel()
    selected = mask[a]
    i, j = a[selected], b[selected]
    degree = np.maximum(1, np.bincount(i, minlength=len(values)))[:, None]
    for _ in range(steps):
        sums = np.zeros_like(values)
        np.add.at(sums, i, values[j])
        values[mask] += rate*(sums[mask]/degree[mask]-values[mask])
    return values


def cut_plane(p, t, uv, height, sign):
    """Clip across shared edges once, preserving UV seams per corner."""
    side = (p[:, 1]-height)*sign > 0
    keep = side[t].all(1)
    cross = np.flatnonzero(side[t].any(1) & ~keep)
    cache, vertices, added, coords = {}, [], [], []
    for f in cross:
        corners = []
        for j, b in enumerate(t[f]):
            a = t[f, j-1]
            if side[a] != side[b]:
                key = min(a, b), max(a, b)
                u = (height-p[a, 1])/(p[b, 1]-p[a, 1])
                if key not in cache:
                    cache[key] = len(p)+len(vertices)
                    vertices.append((1-u)*p[a]+u*p[b])
                corners.append((cache[key], (1-u)*uv[f, j-1]+u*uv[f, j]))
            if side[b]:
                corners.append((b, uv[f, j]))
        for j in range(2, len(corners)):
            ids, tex = zip(corners[0], corners[j-1], corners[j])
            added.append(ids)
            coords.append(tex)
    subset, dense = np.unique(np.vstack([t[keep], added]), return_inverse=True)
    return np.vstack([p, vertices])[subset], dense.reshape(-1, 3), np.vstack([uv[keep], coords])


def tone_uv(tone):
    """The clean rear fabric strip spans grey-purple shadow to highlight."""
    return np.stack((np.full_like(tone, 1819.5, dtype=float),
                     3661.5 + np.clip((tone-94)/15, 0, 1)*50), axis=-1)/4096


def isolate(points, faces, uv):
    p, t, uv = seal_contacts(points, faces, uv)
    x, y, z = p.T
    arms = arms_below(p, t, 850)
    selection = (~arms[t]).all(1) & (y[t].max(1)<800) & (y[t].min(1)>85)
    t, uv = t[selection], uv[selection]
    p, t, uv = cut_plane(p, t, uv, 716.5, -1)
    p, t, uv = cut_plane(p, t, uv, 130.2, 1)
    x, y, z = p.T
    # Restore the two small contact patches where hand and thigh were fused.
    # Never smooth the rear silhouette or the original folds behind each leg.
    contact = (abs(x)>81) & (y>493) & (y<648) & (z>-23) & (z<44)
    patches = contact[t].any(1)
    tone = 103+3*smooth(490,642,y)-np.where(x>0,5,11)*smooth(3,49,z)
    uv[patches] = tone_uv(tone[t[patches]])
    diffuse(p, t, contact & (abs(x)>93) & (z>-11) & (z<39), 7, .35)
    return p, t, uv


def bind_palette(resources, names):
    """The lower skeleton of Character.standingPose is HairBrush at frame 0."""
    rig = json.loads((resources/'pet.json').read_bytes())
    start = next(clip['offset'] for clip in rig['clips'] if clip['name']=='HairBrush')
    bones = rig['bones']
    pose = np.fromfile(resources/'motion.bin', '<f4', count=10*len(bones),
                       offset=start*4).reshape(-1, 10).astype(float)
    world, skin = [], {}
    for bone, v in zip(bones, pose):
        x, y, z, w = v[3:7]
        k = np.array([[0,-z,y],[z,0,-x],[-y,x,0]])
        local = np.eye(4)
        local[:3, :3] = (np.eye(3)+2*(w*k+k@k))*v[7:]
        local[:3, 3] = v[:3]
        parent = bone['parent']
        world.append(local if parent<0 else world[parent]@local)
        matrix = world[-1]@np.asarray(bone['inverse']).reshape(4,4).T
        matrix[:3, 3] *= 1000
        skin[bone['name']] = matrix
    return np.stack([skin['mixamorig:'+n] for n in names])


def boundary(t):
    edges = np.vstack([t[:,[0,1]], t[:,[1,2]], t[:,[2,0]]])
    _, i, n = np.unique(np.sort(edges, axis=1), axis=0, return_index=True, return_counts=True)
    return edges[i[n == 1]]


def bridge(points, faces, uv, rim, rings):
    """Add turned lips to the top and both cuffs, retaining the scan's winding."""
    ids, ab = np.unique(rim, return_inverse=True)
    a, b = ab.reshape(-1,2).T
    bottom, start = ids, len(points)
    new_faces, new_uv = [], []
    # Continue the illumination around the sides of the waist opening.
    ring = points[ids]
    illumination = 12*(ring[:,0]/81)**4-6 if ring[:,1].mean()>500 else np.zeros(len(ring))
    old_tone = 100+illumination
    for q, tone in rings:
        top = start+np.arange(len(ids))
        new_faces.extend((np.stack([bottom[b], bottom[a], top[a]],1),
                          np.stack([bottom[b], top[a], top[b]],1)))
        tone = tone+illumination
        new_uv.extend([tone_uv(np.stack([old_tone[b],old_tone[a],tone[a]],1)),
                       tone_uv(np.stack([old_tone[b],tone[a],tone[b]],1))])
        bottom, start, old_tone = top, start+len(ids), tone
    return (np.vstack([points, *(q for q,_ in rings)]), np.vstack([faces,*new_faces]),
            np.vstack([uv,*new_uv]))


def fit_outline(q, faces):
    """Match the front and back references without moving the foot pivots.

    Each row specifies height, half the overall width and half the space
    between the legs, in mm. Trace the garment, excluding hands and shoes.
    Blend near the original top edge and keep the scanned depth and folds.
    """
    profile = np.array([
        [128, 84.0, 39.2], [146, 84.0, 38.3], [160, 84.7, 36.0],
        [179, 85.8, 33.1], [209, 87.8, 27.4], [238, 89.1, 23.8],
        [265, 89.3, 22.5], [289, 88.2, 22.4], [318, 86.2, 22.1],
        [339, 85.0, 20.0], [361, 85.5, 16.6], [381, 86.4, 14.8],
        [407, 88.7, 14.2], [435, 91.8, 13.9], [471, 96.2, 13.0],
        [512, 101.1, 11.5], [545, 104.0, 9.5], [570, 105.3, 7.5],
        [587, 105.7, 6.5], [605, 105.5, 0], [628, 104.4, 0],
        [650, 102.0, 0], [676, 97.6, 0], [701, 91.2, 0],
        [724, 83.6, 0], [742, 75.8, 0],
    ])
    x, h, _ = q.T
    # Lower the rise slightly. Keep the waist, knee joint and ankle anchored.
    h -= 12*smooth(438, 578, h)*smooth(723, 642, h)
    levels = np.arange(128, 743, 2)
    sections = [abs(cross_section(q, faces, level)[:, 0]) for level in levels]

    def offset(column):
        desired = np.interp(levels, profile[:, 0], profile[:, column])
        actual = [s.max() if column == 1 else s.min() for s in sections]
        delta = desired - actual
        if column == 2:
            delta[levels > 580] = delta[levels == 580][0]
        # Smooth the corrections, not the actual cloth surface.
        kernel = np.exp(-.5*(np.arange(-10, 11)/4)**2)
        curve = np.convolve(np.pad(delta, 10, mode='edge'), kernel/kernel.sum(), 'valid')
        return np.interp(h, levels, curve)

    outer = offset(1)
    inner = offset(2)
    # The upper leg has a shared seam. Move outer contours independently
    # from the inner thigh to retain the source seam and centre line.
    span = smooth(24, 87, abs(x))
    shift = span*outer + (1-span)*inner*smooth(610, 572, h)
    x += np.sign(x)*shift*smooth(0, 10, abs(x))*smooth(741, 712, h)


def dress(p, t, uv, jeans, palette):
    """Keep the original rear curve, soften the side seam. Match the openings
    and centre each lower leg over its original foot and knee pivots."""
    border = boundary(t)
    top = border[p[border[:,0],1]>715]
    low = border[p[border[:,0],1]<131]
    assert len(top)+len(low)==len(border)
    x, y, z = p.T
    q = p + [.68, 14, -9]
    # Fit the existing white tee's exposed waist. Interpolate its actual
    # turned edge, including the lower front rise and higher back.
    base = np.frombuffer(jeans['vertices'], '<f4').reshape(-1,8)
    panel = np.unique(np.frombuffer(jeans['parts'][0]['indices'], '<u4'))
    ring = base[panel[base[panel,7]==0]]
    assert len(ring)==66
    angle = (ring[:,6]*1024-np.where(ring[:,6]>.5,512,0)-.5)*64/511
    angle *= np.where(ring[:,6]>.5,1,-1)
    order = angle.argsort()
    a = np.arctan2(q[:,0]/94,(z-14)/57)
    edge = np.stack([np.interp(a*32/np.pi,angle[order],component[order]*1000)
                     for component in ring[:,:3].T],1)
    radial = np.column_stack((np.sin(a),np.zeros(len(a)),np.cos(a)))
    q[:,2] -= 5.5*smooth(632,683,y)*smooth(-28,49,z)
    # Match the slope as well as the radius of the waistband. Extending
    # the tangent into the yoke avoids a ledge where the scan was cut.
    lip = edge + radial*6 - [0,19,0]
    # A shallower turn on the back avoids a ledge below the high point
    # of the waistband. Continue along the tangent below the seam.
    lip[:,2] += (1.8 - .095*(716.5-y))*smooth(-20,-48,z)
    lip[:,1] += y-716.5
    lip += (716.5-y)[:,None]*radial*[.42,0,.235]
    q += smooth(659,716.5,y)[:,None]*(lip-q)

    # Blend the front of the yoke into the midriff without altering the back.
    q[:,2] -= 4.3*np.exp(-((q[:,1]-706)/21)**2)*smooth(0,48,z)*smooth(743,720,q[:,1])
    # Position the calf over the knee and shoe. Leave clearance around the
    # bare ankle or ribbed sock shared with jeans.
    s = np.sign(q[:,0])
    q[:,1] += np.interp(y,[130.2,240,365,490],[-13.2,2,13,0])
    q[:,0] += s*np.interp(y,[130,180,265,315,365,415,505],[14,10,2,3,10,8,0])
    q[:,2] += np.interp(y,[130,275,365,435,525],[6,6,2,0,0])
    theta = np.arctan2(x+.68-s*46.8,(z+29)*.93)
    cuff = np.column_stack((s*61.6+22.5*np.sin(theta), q[:,1], -31+25.2*np.cos(theta)))
    q += smooth(199,142,y)[:,None]*(cuff-q)
    it = np.unique(top)
    il = np.unique(low)
    r = radial[it].copy()
    r[:,2] *= 1-.25*smooth(-20,-48,z[it])
    band = [(edge[it]+r*dr-[0,dh,0],tone) for dh,dr,tone in
            [(10,2.7,102),(3,.9,103),(0,0,101),(-.4,-1,105),(.4,-2.5,98),(6,-4.5,94)]]
    q, t, uv = bridge(q,t,uv,top,band)
    r = np.column_stack((np.sin(theta[il]),np.zeros(len(il)),np.cos(theta[il])))
    hems = [(q[il]+r*dr-[0,dh,0],tone) for dh,dr,tone in
            [(1,.3,95),(3,.2,98),(5,0,95),(5.5,-1.2,94),(2,-3,94)]]
    q, t, uv = bridge(q,t,uv,low,hems)
    fit_outline(q,t)
    x, y, z = q.T
    # Bind across connected panels. Interpolate continuously at the rise,
    # and let each leg move on its own below the crotch.
    # The tee's waist insert is entirely pelvis-bound from 731 to 753 mm.
    # Match it above the yoke so raising either knee cannot pull a gap open.
    thigh = (1-smooth(611,751,y-5+5*smooth(-35,32,z)))*(1-smooth(640,722,y))
    shin = 1-smooth(338,450,y)
    left = smooth(-25,25,x)
    wt = {'Hips':1-thigh, 'LeftUpLeg':left*(thigh-shin), 'RightUpLeg':(1-left)*(thigh-shin),
          'LeftLeg':shin*(x>0), 'RightLeg':shin*(x<0)}
    weights = np.column_stack([wt.get(k,np.zeros(len(q))) for k in jeans['bones']])
    diffuse(weights,t,(y>563)&(y<708),5)
    if not np.all(weights[y > 730, jeans['bones'].index('Hips')] == 1):
        raise ValueError('The waistband must follow the pelvis')
    ids = np.argsort(-weights,axis=1,kind='stable')[:,:4]
    weights = np.take_along_axis(weights,ids,axis=1)
    weights /= weights.sum(1,keepdims=True)
    skin = np.einsum('ij,ijab->iab',weights,palette[ids])
    bind = np.linalg.solve(skin[:,:3,:3],(q-skin[:,:3,3])[:,:,None])[:,:,0]
    return bind, t, uv, ids, weights, q


def bake(jeans_path, resources, path, **scan):
    jeans = plistlib.loads(jeans_path.read_bytes())
    palette = bind_palette(resources,jeans['bones'])
    p, t, uv = isolate(**scan)
    vertices, faces, coords, joints, weights, posed = dress(p,t,uv,jeans,palette)
    a,b,c = vertices[faces].transpose(1,0,2)
    normals = np.zeros_like(vertices)
    area = np.cross(b-a,c-a)
    for col in faces.T:
        np.add.at(normals,col,area)
    normals /= np.maximum(np.linalg.norm(normals,axis=1,keepdims=True),1.e-8)
    chart, new = np.unique(np.column_stack((faces.ravel(),coords.reshape(-1,2))),
                           axis=0,return_inverse=True)
    use = chart[:,0].astype(int)
    v = np.column_stack((vertices[use]/1000,normals[use],chart[:,1:]))
    assert np.isfinite(v).all() and np.isfinite(weights).all()
    # Reuse the ankle surface and bindings above the existing shoes.
    ankle = next(m for m in jeans['parts'] if m['finish']=='skin')
    ids, remap = np.unique(np.frombuffer(ankle['indices'],'<u4'),return_inverse=True)
    result = jeans.copy()
    for key, values, dtype in [('vertices',v,'<f4'),('joints',joints[use],'<u2'),('weights',weights[use],'<f4')]:
        old = np.frombuffer(jeans[key],dtype).reshape(-1,values.shape[1])
        insert = old[ids].copy()
        if key == 'vertices':
            # Shorten only the concealed portion of the ankle. The source
            # jeans had a wider opening and covered a longer skin insert.
            inset = .085*smooth(.118,.155,insert[:,1])
            insert[:,0] -= inset*(insert[:,0]-np.sign(insert[:,0])*.061)
            insert[:,2] -= inset*(insert[:,2]+.031)
            insert[:,1] -= .40*np.maximum(insert[:,1]-.100,0)
        result[key] = np.vstack((values,insert)).astype(dtype).tobytes()
    result['parts'] = [dict(finish='yoga',indices=new.astype('<u4').tobytes()),
                       dict(finish='skin',indices=(remap+len(v)).astype('<u4').tobytes())]
    path.write_bytes(plistlib.dumps(result,fmt=plistlib.FMT_BINARY))
    print('Leggings',len(v),'vertices',len(faces),'triangles')
    return p,t,posed,faces


def cross_section(p, faces, h, one_leg=False):
    """Intersect triangles with a horizontal plane in standing coordinates."""
    y = p[faces, 1]
    a = faces[(y.min(1) < h) & (y.max(1) >= h)]
    if one_leg:
        a = a[p[a, 0].mean(1) > 0]
    b = a[:, [1, 2, 0]]
    crossing = (p[a, 1] < h) != (p[b, 1] < h)
    src, dst = p[a[crossing]], p[b[crossing]]
    t = (h-src[:, 1])/(dst[:, 1]-src[:, 1])
    return src+(dst-src)*t[:, None]


def check_fit(source, original, posed, faces):
    # Check the outer fabric, below the inward turn of the waistband.
    for label, height in [('waist', 734), ('hip', 631), ('thigh', 550), ('calf', 271)]:
        cut = cross_section(posed, faces, height, one_leg=height < 580)
        length = np.linalg.norm(cut[::2]-cut[1::2], axis=1).sum()
        print(f'{label} section at {height} mm: {length:.2f} mm')
        if not length > 0:
            raise ValueError('Missing section at '+label)

    # Compare peak depth after aligning the two standing poses. The rise
    # has moved down, so compare the peaks instead of their old heights.
    def hip(p, t):
        cuts = [cross_section(p, t, h) for h in range(570, 665, 2)]
        return max(np.ptp(c[:, 0]) for c in cuts), min(c[:, 2].min() for c in cuts)
    old, rear = hip(source, original)
    new, back = hip(posed, faces)
    print(f'Max hip width: {old:.2f} -> {new:.2f} mm')
    if abs(rear-9-back) > .1:
        raise ValueError('Rear depth changed')
    # Check the rise, knee and lower leg against the reference silhouette.
    if not 210 < new < 213:
        raise ValueError('Unexpected hip width')
    for h, width in [(734,157), (690,188), (650,203), (520,202),
                     (360,171), (260,178), (132,168)]:
        if abs(np.ptp(cross_section(posed, faces, h)[:, 0])-width) > 3:
            raise ValueError(f'Unexpected width at {h} mm')
    if min(abs(cross_section(posed, faces, 585)[:, 0])) < 5 or min(abs(
            cross_section(posed, faces, 592)[:, 0])) > 1:
        raise ValueError('Check the rise')


def fabric_atlas(src, mesh, dest, background=(.38, .36, .44, 1), lining=None, saturation=1):
    """Retain the first item's UV tiles with a mipmap margin."""
    import bpy
    data = plistlib.loads(mesh.read_bytes())
    uv = np.frombuffer(data['vertices'], '<f4').reshape(-1, 8)[:, 6:]
    indices = np.frombuffer(data['parts'][0]['indices'], '<u4').reshape(-1, 3)
    grid = np.clip(np.floor(uv[indices]*512).astype(int), 0, 511)
    tiles = np.zeros((512, 512), dtype=bool)
    for (x, y), (u, v) in zip(grid.min(1), grid.max(1)):
        tiles[max(0, y-1):v+2, max(0, x-1):u+2] = True
    image = bpy.data.images.load(str(src))
    pixels = np.empty((4096, 4096, 4), np.float32)
    image.pixels.foreach_get(pixels.ravel())
    if saturation != 1:
        # Retain the source shading while reducing reflected colour on whites.
        rgb = pixels[:, :, :3]
        grey = rgb @ np.array([.27, .60, .13], dtype='f')
        rgb *= saturation
        rgb += grey[..., None]*(1-saturation)
    pixels[::-1][~tiles.repeat(8, axis=0).repeat(8, axis=1)] = background
    if lining is not None:
        pixels[::-1][:24, :24] = lining
    image.pixels.foreach_set(pixels.ravel())
    image.filepath_raw = str(dest.resolve())
    image.file_format = 'JPEG'
    image.save()
    bpy.data.images.remove(image)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('glb', type=Path, help='original Hunyuan export')
    parser.add_argument('resources', type=Path, help='built app Contents/Resources')
    parser.add_argument('output', type=Path, help='directory for yoga.mesh and yoga.jpg')
    args = parser.parse_args()
    jeans = Path(__file__).resolve().parents[1]/'Resources/Clothing/jeans.mesh'
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        scan = reduce_scan(args.glb, folder)
        mesh = folder/'yoga.mesh'
        check_fit(*bake(jeans, args.resources, mesh, **scan))
        args.output.mkdir(parents=True, exist_ok=True)
        fabric_atlas(folder/'yoga.jpg', mesh, args.output/'yoga.jpg')
        (args.output/'yoga.mesh').write_bytes(mesh.read_bytes())


if __name__ == '__main__':
    main()
