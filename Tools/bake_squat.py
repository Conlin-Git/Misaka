"""Blender 4.5: bake the two trouser charts' squat key and fabric UV layer.

Pass the Clothing folder and the destination .blend. No rendered references
are required. Coordinates in the key are pelvis-local offsets after skinning.
"""
from pathlib import Path
import plistlib
import sys

import bpy
import numpy as np


def ease(a, b, x):
    t = np.clip((x-a)/(b-a), 0, 1)
    return t*t*(3-2*t)


# Pattern height, vertical and forward offsets in millimetres. Fit the change
# in tangent over the full rear arc in Air_Squat and the wide crouch together.
# Ease the thigh before feeding the lower edge into the turn. The centre seam
# keeps some support without following the highest point of either thigh.
PROFILE = np.array([
    (520,0,0), (538,.28,0), (547,.73,.01), (556,1.33,.02), (565,2.08,.03),
    (574,2.29,.01), (583,1.71,0), (592,.30,.02), (601,-1.53,.09),
    (610,-2.92,.21), (615,-3.09,.25), (625,-1.80,.06), (635,.35,-.46),
    (645,2.26,-1.22), (655,3.01,-1.96), (667,2.45,-2.43), (680,1.2,-2.64),
    (688,.15,-2.77), (694,-.22,-2.93), (700,-.03,-2.99), (706,.25,-2.23),
    (712,.20,-.92), (717,.06,-.18), (722,0,0)])


def relief(h, col, jeans):
    # Preserve the length between the pocket mouth (~682) and its corners
    # (~620). Put the extra fabric BELOW the pocket, avoiding a pinch at
    # the yoke. Both ends stay fixed. Taper before the centre UV split.
    take = np.interp(h, [475,520,565,592,610,615,625,635,645,655,667,680,688,694,700,706,712,717,722],
                      [0,6,19,32,39,40,38,34,29,26,24,20,16,12,8,4,1,0,0])
    panel = ease(10,21,col)*ease(32,28,col)
    band = ease(490,610,h)*ease(717,694,h)
    outseam = np.interp(h,[475,502,520,538,547,556,565,574,583,592,601,610,615,625,635,645,655,667,680,694,706,717],
                          [0,.18,.50,.82,.84,.79,.69,.56,.51,.6,.82,1.13,1.35,1.58,1.65,1.55,1.29,1.07,.94,.80,.31,0])
    if jeans:
        # Straighten the outseam as it turns up from the thigh. The panel
        # widens toward the centre so the inner stitch stays off the split.
        shift = (.64+.085*(col-23))*ease(11,18,col)*ease(32,28,col)*band
        shift += outseam*ease(9,15,col)*ease(19,15,col)
        # Balance the outer and inner runs as the cloth rolls out of sight.
        shift += .32*ease(13,18,col)*ease(23,18,col)*ease(642,668,h)*ease(700,672,h)
        take += (3.8*ease(655,688,h)*ease(711,688,h)-4*ease(604,632,h)*ease(666,638,h))*ease(11,18,col)*ease(23,18,col)
        take *= 1-.24*ease(21,17,col)*ease(593,630,h)*ease(683,655,h)
    else:
        shift = .16*(col-22)/6*panel*band
        shift += .92*outseam*ease(9,15,col)*ease(20,15,col)
        take *= .76
    return np.column_stack([shift*511/(64*1024),take*panel/635])


def bake(root, pattern, fabric, offset):
    with (root/(pattern+'.mesh')).open('rb') as source:
        src = plistlib.load(source)
    vertices = np.frombuffer(src['vertices'],'<f4').reshape(-1,8)
    faces = next(p['indices'] for p in src['parts'] if p['finish'] == fabric)
    ids, loops = np.unique(np.frombuffer(faces,'<u4'),return_inverse=True)
    uv = vertices[ids,6:].astype(float)
    h = np.rint(750-635*uv[:,1])
    col = np.rint(((uv[:,0]*1024)%512-.5)*64/511)
    xyz = vertices[ids][:,[0,2,1]]*[1,-1,1]
    mesh = bpy.data.meshes.new(pattern)
    mesh.from_pydata(xyz.tolist(),[],loops.reshape(-1,3).tolist())
    mesh.update()
    obj = bpy.data.objects.new(pattern,mesh)
    bpy.context.collection.objects.link(obj)
    obj.location.x = offset
    for face in mesh.polygons:
        face.use_smooth = True
    obj.shape_key_add(name='Basis')
    key = obj.shape_key_add(name='Squat • pelvis correction',from_mix=False)
    strength = ease(11,22,col)*(1-.64*ease(28,32,col))
    # The sewn join at 615 is welded. Fade on both sides of the inner leg.
    strength *= np.where(col > 32, 0, 1)
    strength *= 1-ease(29,32,col)*ease(640,615,h)
    dy, dz = [np.interp(h,PROFILE[:,0],v)*strength*.001 for v in PROFILE[:,1:].T]
    moved = xyz + np.column_stack([dy*0,-dz,dy])
    key.data.foreach_set('co',moved.astype('f').ravel())
    # When the knees open, the front panel rotates beneath the pelvis.
    # Keep the quadriceps continuous from the knee to the outer hip, with
    # a second key that only acts in a wide stance. Ease across the fly UV
    # split but leave the back pocket and the inside leg contact untouched.
    opened = obj.shape_key_add(name='Wide crouch • thigh support',from_mix=False)
    thigh = np.interp(h,[421,439,466,484,502,520,538,547,556,565,574,583,592,
                         601,610,615,625,635,645,655,667,680,688,694,700,706,712],
                       [0,-1,-3.3,-5.3,-6.8,-7.0,-5.1,-3.0,.1,3.7,7.7,11.6,15.0,
                        17.6,19,19.6,20,19.8,18.8,16.7,13.1,8.7,5.8,3.8,2,0.7,0])
    wrap = np.where(col>32,col-64,col)
    thigh *= ease(-9,7,wrap)*ease(21,15,wrap)
    thigh *= 1-.65*ease(560,503,h)*ease(9,16,wrap)
    # Smooth the transition from the inner quadriceps into the outer
    # surface. At oblique angles the silhouette crosses the front UV seam.
    thigh += 5.5*np.exp(-((h-555)/40)**2)*ease(465,510,h)*ease(640,602,h)*ease(-5,5,wrap)*ease(15,8,wrap)
    thigh -= 1.9*np.exp(-((h-510)/22)**2)*ease(439,475,h)*ease(590,560,h)*ease(-6,1,wrap)*ease(11,4,wrap)
    lifted = xyz.copy()
    lifted[:,2] += thigh*.001
    opened.data.foreach_set('co',lifted.astype('f').ravel())
    target = uv + relief(h,col,pattern=='jeans')
    for name,st in [('Standing',uv),('Squat',target)]:
        layer = mesh.uv_layers.new(name=name)
        layer.data.foreach_set('uv',(st[loops]*[1,-1]+[0,1]).astype('f').ravel())
    mesh.uv_layers.active_index = 0
    mat = bpy.data.materials.new(fabric)
    mat.use_nodes = True
    nodes = mat.node_tree.nodes
    image = nodes.new('ShaderNodeTexImage')
    image.image = bpy.data.images.load(str(root/('denim.jpg' if pattern=='jeans' else 'fleece.png')))
    image.image.pack()
    image.location = (-540,300)
    shader = nodes['Principled BSDF']
    shader.inputs['Roughness'].default_value = .78
    mat.node_tree.links.new(image.outputs[0],shader.inputs['Base Color'])
    texture = nodes.new('ShaderNodeTexImage')
    texture.image = bpy.data.images.load(str(root/(fabric+'-normal.png')))
    texture.image.colorspace_settings.name = 'Non-Color'
    texture.image.pack()
    texture.location = (-840,-80)
    normal = nodes.new('ShaderNodeNormalMap')
    normal.location = (-500,-80)
    mat.node_tree.links.new(texture.outputs[0],normal.inputs['Color'])
    mat.node_tree.links.new(normal.outputs[0],shader.inputs['Normal'])
    mesh.materials.append(mat)
    # Round-trip Blender's actual shape key and loop UV, retaining original
    # panel indices. The application interpolates both with the same driver.
    co = np.empty(xyz.shape,dtype='f')
    key.data.foreach_get('co',co.ravel())
    mapped = np.empty((len(loops),2),dtype='f')
    mesh.uv_layers['Squat'].data.foreach_get('uv',mapped.ravel())
    mapped[:,1] = 1-mapped[:,1]
    result = np.zeros((len(vertices),5),dtype='<f4')
    result[ids,:2] = (co-xyz)[:,[2,1]]*[1,-1]
    result[ids[loops],2:4] = mapped-uv[loops]
    opened.data.foreach_get('co',co.ravel())
    result[ids,4] = co[:,2]-xyz[:,2]
    result[np.abs(result)<1e-7] = 0
    assert not result[ids[(h>=722)|(h<=475)],:4].any()
    assert not result[ids[(h>=712)|(h<=421)],4].any()
    assert np.max(np.linalg.norm(result[:,:2],axis=1)) < .005
    tri = loops.reshape(-1,3)
    mask = ((h[tri]>=475)&(h[tri]<=722)&(col[tri]<=32)).all(axis=1)
    def area(st):
        a,b,c = st[tri[mask]].transpose(1,0,2)
        return (b[:,0]-a[:,0])*(c[:,1]-a[:,1])-(b[:,1]-a[:,1])*(c[:,0]-a[:,0])
    base = area(uv)
    for t in np.linspace(0,1,11):
        ratio = area(uv+result[ids,2:4]*t)/base
        assert ratio.min() > .12, (pattern,t,ratio.min())
    result.tofile(root/(pattern+'-squat.bin'))
    print(pattern, 'vertices',len(ids),'min UV area ratio',ratio.min())


if __name__ == '__main__':
    root, scene = [Path(v).resolve() for v in sys.argv[1:]]
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.context.preferences.filepaths.save_version = 0
    bake(root,'jeans','denim',-.15)
    bake(root,'joggers','fleece',.15)
    bpy.ops.wm.save_as_mainfile(filepath=str(scene),compress=True)
