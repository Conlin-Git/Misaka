"""Blender 4.5 garment finishing pass for tailor.py.

All Blender objects are in metres, Z up. Keep UVs on face corners while
sewing, split them only on export for SceneKit. The Blender project retains
the quad cages, live subdivision, material slots and bone vertex groups.
"""
from math import pi, exp, sin
import bpy
import bmesh
import numpy as np
from mathutils import Vector

colors = {
    'skin': (233,190,168), 'midriff': (233,190,168), 'cotton': (240,240,245),
    'binding': (230,230,235), 'thread': (211,211,218), 'armhole': (220,220,226),
    'denim': (63,89,125), 'loops': (56,79,112), 'button': (198,164,126),
    'buttonEdge': (155,122,88), 'patent': (23,12,17), 'instep': (233,190,168),
    'silver': (179,173,164), 'rubber': (36,35,40),
    'sockRib': (236,234,232), 'bareLeg': (238,191,168),
}


def jersey(folder):
    image = bpy.data.images.load(str((folder/'cotton.jpg').resolve()))
    image.name = 'Cotton jersey'
    image.pack()


def start(folder):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.context.preferences.filepaths.save_version = 0
    bpy.context.scene.unit_settings.system = 'METRIC'
    jersey(folder)
    bpy.context.scene.unit_settings.length_unit = 'MILLIMETERS'
    image = bpy.data.images.load(str((folder/'denim.jpg').resolve()))
    image.name = 'Washed denim'
    image.pack()


def material(name):
    if name in bpy.data.materials:
        return bpy.data.materials[name]
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    node = mat.node_tree.nodes.get('Principled BSDF')
    mat.diffuse_color = tuple((v/255)**2.2 for v in colors.get(name,(27,25,28)))+(1,)
    node.inputs['Base Color'].default_value = mat.diffuse_color
    if name in ('denim','loops','cotton','binding','thread','armhole'):
        tex = mat.node_tree.nodes.new('ShaderNodeTexImage')
        tex.image = bpy.data.images['Washed denim' if name in ('denim','loops') else 'Cotton jersey']
        tex.location = (-440,300)
        mat.node_tree.links.new(tex.outputs['Color'],node.inputs['Base Color'])
    if name in ('silver','button','buttonEdge'):
        node.inputs['Metallic'].default_value = .72
    node.inputs['Roughness'].default_value = .16 if name == 'patent' else .34 if name.startswith('button') else .76
    return mat


def make_object(name, mesh):
    obj = bpy.data.objects.new(name,mesh)
    bpy.context.collection.objects.link(obj)
    return obj


def pelvic_support(obj, src, ids):
    """Author the rear panel as a pair of pose-space shape keys.

    Coordinates are millimetres in the pelvis frame, after leg skinning.
    The centre line shares both sides. All corrections go to zero below
    the turn of the thigh and before the waistband, loops and hardware.
    """
    uv = np.asarray(src.uv)[list(ids)]
    row = np.rint(750-635*uv[:,1])
    col = np.rint(((uv[:,0]*1024)%512-.5)*64/511)
    def feather(x, start, end):
        u = np.clip((x-start)/(end-start),0,1)
        return u*u*(3-2*u)

    # The rise is sewn across both panels. Paint the same falloff across
    # their UV splits and keep the leg weights intact for the seated morph.
    x = np.array([abs(v.co.x)*1000 for v in obj.data.vertices])
    follow = feather(row,510,615)*feather(row,714,646)*feather(x,94,12)
    group = obj.vertex_groups.new(name='Rise follow')
    src.rise_follow = np.zeros(len(src.points),dtype=np.uint8)
    for i, vertex in enumerate(ids):
        if follow[i] > 0:
            group.add([i],float(follow[i]),'REPLACE')
            src.rise_follow[vertex] = round(255*group.weight(i))
    # Space the rows along the turn of the back panel, with extra
    # length under the pocket. Ease back towards the sewn centre so it
    # does not become the lowest point when both thighs are folded.
    # Each station is (pattern height, drop, depth), in millimetres.
    profile = np.array([
        (439,0,0),(493,7,0),(538,18,3),(565,25,7),(583,32,12),(601,43,20),
        (615,55,29),(625,63,37),(635,68,44),(645,68,49),(655,63,54),
        (667,53,58),(680,40,56),(688,30,50),(694,21,43),(700,13,32),
        (706,6,21),(712,2,11),(717,.5,5),(722,0,0)])
    down, back = (np.interp(row,profile[:,0],profile[:,i]) for i in (1,2))
    strength = feather(col,7,27)*feather(col,49,32)
    seam = feather(col,26,33)*feather(col,45,34)
    # Give the outseam room to turn at the front corner of the pocket.
    side = feather(col,9,16)*feather(col,25,18)
    down *= 1-.38*seam+.20*side*feather(row,520,610)*feather(row,690,640)
    back *= (1-.09*seam)*feather(col,10,25)
    left = .5+(.5-(uv[:,0]<.5))*feather(np.abs(col-32),0,10)
    rear = np.column_stack((np.zeros(len(row)),back,-down))*strength[:,None]*.001
    obj.shape_key_add(name='Basis')
    src.support = np.zeros((len(src.points),4),dtype='<f4')
    src.support[list(ids),:3] = rear[:,[0,2,1]]*[1,1,-1]
    src.support[list(ids),3] = left
    for side, weight in [('L',left),('R',1-left)]:
        key = obj.shape_key_add(name='Pelvis fold.'+side,from_mix=False)
        group = obj.vertex_groups.new(name='Support.'+side)
        for i in np.flatnonzero((strength*down*weight)>0):
            key.data[int(i)].co += Vector(rear[i]*weight[i])
            group.add([int(i)],float(strength[i]*weight[i]),'REPLACE')
    for group,mask in [('Belt anchor',row>=722),('Thigh.L',(row<615)&(uv[:,0]>.5)),
                       ('Thigh.R',(row<615)&(uv[:,0]<.5))]:
        obj.vertex_groups.new(name=group).add(np.flatnonzero(mask).tolist(),1,'REPLACE')


def panel(src, finishes, name, order=None):
    ids, faces, slots = {}, [], []
    for slot,finish in enumerate(finishes):
        tris = src.parts[finish]
        for i in range(0,len(tris),2):
            a,b,c = tris[i]
            x,y,d = tris[i+1]
            if b==d:  # reversed winding on the opposite side of the garment
                b,c,d = y,b,c
            else:
                assert (a,c)==(x,y)
            faces.append(tuple(ids.setdefault(k,len(ids)) for k in (a,b,c,d)))
            slots.append(slot)
    data = bpy.data.meshes.new(name)
    points = [(x*.001,-z*.001,y*.001) for x,y,z in (src.points[k] for k in ids)]
    data.from_pydata(points,[],faces)
    obj = make_object(name,data)
    for finish in finishes:
        data.materials.append(material(finish))
    data.polygons.foreach_set('material_index',slots)
    data.polygons.foreach_set('use_smooth',[True]*len(faces))
    uv = data.uv_layers.new()
    coords = [src.uv[k] for k in ids]
    for loop in data.loops:
        u,v = coords[loop.vertex_index]
        uv.data[loop.index].uv = (u,1-v)
    groups = {}
    for i,key in enumerate(ids):
        for bone,w in src.weights[key].items():
            if w<=0:
                continue
            if bone not in groups:
                groups[bone] = obj.vertex_groups.new(name=bone)
            groups[bone].add([i],float(w),'REPLACE')
    data.update()
    if order is not None:
        # A reversed pair of triangles visits the vertices in a different
        # order from the sewn quad. Preserve the actual Blender-to-source map.
        order.extend(ids)
    if finishes in (['denim'], ['fleece']):
        pelvic_support(obj,src,ids)
    return obj


def ease_armholes(bm):
    # The cloth around each armhole settles into the curve of the seam. Relax the first
    # rings on both sides of it, holding the seam itself and everything further away.
    ring = {v for f in bm.faces if f.material_index==3 for v in f.verts}
    level = {v:0 for v in ring}
    front = ring
    for step in range(1,6):
        front = {e.other_vert(v) for v in front for e in v.link_edges} - set(level)
        front = {v for v in front if all(f.material_index in (0,3) for f in v.link_faces)}
        level.update({v:step for v in front})
    # Next to the seam the sleeve keeps its first narrow row, or the stitching drawn on that
    # row widens with it. The sleeve charts lie below v = .69 in the atlas.
    uv = bm.loops.layers.uv.active
    sleeve = {v for v,k in level.items() if k==1 and 1-v.link_loops[0][uv].uv.y>.69}
    # The shoulder is a ridge. Averaging would let it sag between the neck and the sleeve.
    def ridge(z):
        t = min(1,max(0,(z-.922)/.018))
        return 1-.9*t*t*(3-2*t)
    free = [(v,(0,.55,.5,.42,.30,.16)[k]*(ridge(v.co.z) if abs(v.co.x)<.0745 else 1)) for v,k in level.items() if k and v not in sleeve]
    for _ in range(26):
        moved = [(v,v.co.lerp(sum((e.other_vert(v).co for e in v.link_edges),Vector())/len(v.link_edges),w)) for v,w in free]
        for v,co in moved:
            v.co = co


def sew_jersey(obj, cropped=False):
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    bmesh.ops.remove_doubles(bm,verts=list(bm.verts),dist=1e-6)
    if cropped:
        ease_armholes(bm)
        # Hold the seam where it is sewn. Subdivision would pull it down under the arm and
        # leave a ledge beside it that shows once the arm goes up.
        crease = bm.edges.layers.float.new('crease_edge')
        uv = bm.loops.layers.uv.active
        for edge in bm.edges:
            if len(edge.link_faces) == 2 and len({1-f.loops[0][uv].uv.y>.69 for f in edge.link_faces}) == 2:
                # Full strength under the arm, none over the shoulder.
                z = max(v.co.z for v in edge.verts)
                edge[crease] = .9*min(1,max(0,(.918-z)/.016))
    # Ease only the cap and the underarm junction. Keep turned edges crisp.
    join = [v for v in bm.verts if .86<v.co.z<.948 and .052<abs(v.co.x)<.094
            and not any(f.material_index==3 for f in v.link_faces)]
    for _ in range(0 if cropped else 2):
        bmesh.ops.smooth_vert(bm,verts=join,factor=.38,use_axis_x=True,use_axis_y=True,use_axis_z=True)
    assert all(len(edge.link_faces) in (1,2) for edge in bm.edges)
    border = {e for e in bm.edges if e.is_boundary}
    loops = []
    while border:
        edges = [border.pop()]
        for edge in edges:
            for v in edge.verts:
                for adjacent in v.link_edges:
                    if adjacent in border:
                        edges.append(adjacent)
                        border.remove(adjacent)
        if len(edges) not in (48,96):
            print('open border',[(e.verts[0].index, list(np.round(e.verts[0].co*1000,2))) for e in edges[:18]])
        loops.append(len(edges))
    assert sorted(loops)==[48,48,96,96], ('open seams',loops)
    # The only open edges are the neckline, turned hem and two cuffs.
    print('Blender sewn jersey:',len(bm.faces),'quads, openings',sorted(loops))
    bmesh.ops.recalc_face_normals(bm,faces=list(bm.faces))
    bm.to_mesh(obj.data)
    bm.free()
    sub = obj.modifiers.new('Smooth sewn panels','SUBSURF')
    sub.levels = sub.render_levels = 1
    sub.uv_smooth = 'PRESERVE_BOUNDARIES'


# Folds of the short tee: a path of (angle in degrees, height in mm) from the hem up, 0 at the
# front and positive to her left, then depth and half width in mm. One broad fold falls just
# left of the centre and a faint one beside it. A long bias fold runs from under the chest to
# each side seam. Two cross the back from the armholes to the middle of the hem.
FOLDS = [([(4,789),(4,830),(7,884)],3.8,6.2), ([(-9,789),(-10,812)],1.2,5.0),
         ([(38,789),(43,844),(51,912)],4.4,11.5), ([(-50,789),(-54,836),(-64,884)],2.4,4.8),
         ([(-33,789),(-30,834)],1.6,6.0), ([(95,792),(83,820),(58,886)],5.6,8.5),
         ([(-92,798),(-72,846),(-49,892)],7.0,9.5), ([(-101,862),(-84,872),(-66,884)],3.2,5.5),
         ([(-177,794),(-160,850),(-140,918)],6.6,11.0), ([(-150,794),(-135,836),(-121,880)],5.0,8.5),
         ([(147,794),(127,830),(107,872)],4.0,6.0), ([(173,789),(170,836)],1.6,8.0)]


def drape(angle, y):
    """Depth of the folds in mm at an angle around the body and a height. Works on arrays."""
    total = np.zeros(np.broadcast(angle,y).shape)
    for path, depth, width in FOLDS:
        a, h = np.array(path,float).T
        centre = np.interp(y,h,a)
        d = ((angle-centre+180) % 360-180)*np.pi/180*72
        t = np.clip((y-h[0])/(h[-1]-h[0]),0,1)
        # Fullest a little above the hem, spent by the time it reaches the chest or the armhole.
        amount = depth*np.maximum(np.cos(t*np.pi/2),0)**.9*(.74+.26*np.sin(np.pi*np.minimum(t*2.4,1)))
        w = width*(.92+.45*t)
        total += amount*(-np.exp(-(d/w)**2)+.40*np.exp(-((d-1.8*w)/(1.25*w))**2)+.40*np.exp(-((d+1.8*w)/(1.25*w))**2))
    return total


def sleeve_folds(degrees, f, raised, side):
    """Depth in mm of the folds of a sleeve. 0 is the front, 90 outside, 180 the back and 270 against
    the ribs. f runs from the armhole to the cuff, raised from a hanging to a lifted arm."""
    def valley(path, depth, width):
        a, k = np.array(path,float).T
        d = ((degrees-np.interp(f,k,a)+180) % 360-180)*np.pi/180*29
        def ease(lo, hi, x):
            t = np.clip((x-lo)/(hi-lo),0,1)
            return t*t*(3-2*t)
        on = ease(k[0]-.05,k[0]+.24,f)*(ease(k[-1]+.25,k[-1],f) if k[-1]<1 else 1)
        w = width*(.75+.5*f)
        return depth*on*(-np.exp(-(d/w)**2)+.45*np.exp(-((d-1.8*w)/(1.2*w))**2)+.45*np.exp(-((d+1.8*w)/(1.2*w))**2))
    # Hanging: a pull runs from the armpit over the front and the back, one crease drops from the cap.
    hang = valley([(-40,.12),(-6,.56),(20,1)],2.3,8.0)+valley([(222,.12),(188,.56),(162,1)],2.2,8.0)
    hang = hang+valley([(120,.16),(126,.6),(131,1)],2.4,7.5)+valley([(66,.36),(60,1)],1.0,7.0)+valley([(-62,.08),(-46,.42)],1.3,5.5)
    # Raised: the cloth is drawn from the shoulder down to the underarm.
    lift = valley([(72,.10),(30,.5),(-14,.92)],1.8,6.0)+valley([(110,.10),(150,.5),(194,.92)],1.8,6.0)+valley([(88,.12),(86,.55)],1.2,6.5)
    return hang*(1-raised)+lift*raised


def sculpt(obj):
    # Folds of the body move straight out from its axis. The turned hem and the layer behind
    # it share one offset, so the edge stays a clean line. Sleeves follow their own normal.
    obj.shape_key_add(name='Cut')
    key = obj.shape_key_add(name='Cotton drape')
    key.value = 1
    obj.data.update()
    for v in obj.data.vertices:
        x,z,y = v.co*1000
        a = abs(x)
        side = 1 if x>0 else -1
        if a<86 and y<926:
            angle = np.arctan2(x,-z+2)
            fade = 1-min(1,max(0,(y-862)/50))**2
            delta = float(drape(np.degrees(angle),y))*fade
            # Short pulls from the underarm towards the chest.
            for lift, slope, depth in ((868,.42,.8),(857,.62,.6)):
                d = y-(lift+slope*(a-62))
                delta += depth*(-exp(-(d/4.6)**2)+.5*exp(-((d-8)/5.5)**2))*exp(-((a-64)/13)**2)*(1 if z<0 else .7)
            key.data[v.index].co += Vector((np.sin(angle),-np.cos(angle),0))*(.001*delta)
        elif a>84 and 835<y<950:
            # The sleeve hangs from its cap in two soft pipes.
            t = (a-64)*.83-(y-925)*.56
            r = np.arctan2(-z-20,(a-64)*.56+(y-925)*.83)
            key.data[v.index].co += v.normal*(.001*1.1*np.sin(3*r+side*.6)*exp(-((t-62)/24)**2))


def export(obj, dest):
    # Evaluate Blender's modifiers, then export with interpolated skin weights.
    result = obj.evaluated_get(bpy.context.evaluated_depsgraph_get())
    mesh = result.data
    mesh.calc_loop_triangles()
    uv = mesh.uv_layers.active
    ids = {}
    for face in mesh.loop_triangles:
        indices = []
        for k in face.loops:
            v = mesh.vertices[mesh.loops[k].vertex_index]
            u,t = uv.data[k].uv if uv else (0,0)
            key = (v.index,round(u,6),round(t,6))
            if key not in ids:
                ids[key] = len(dest.points)
                x,z,y = v.co*1000
                dest.points.append((x,y,-z))
                dest.uv.append((u,1-t))
                groups = sorted(v.groups,key=lambda g:-g.weight)[:4]
                total = sum(g.weight for g in groups)
                assert total>.97
                dest.weights.append({obj.vertex_groups[g.group].name:g.weight/total for g in groups})
            indices.append(ids[key])
        dest.parts[mesh.materials[face.material_index].name].append(tuple(indices))


def extract(src, finishes):
    # Remove the low-poly panels before inserting Blender's evaluated surface.
    for name in finishes:
        del src.parts[name]
    ids = {}
    for name,tris in src.parts.items():
        src.parts[name] = [tuple(ids.setdefault(v,len(ids)) for v in tri) for tri in tris]
    src.points = [src.points[i] for i in ids]
    src.weights = [src.weights[i] for i in ids]
    src.uv = [src.uv[i] for i in ids]


def tailor_band(src, band):
    # Cut the loops on the same grain as the photographed waistband. UVs use
    # the actual loop strips in the atlas, including their bar tacks.
    loops = type(src)()
    for angle,centre in [(-.535,44),(.457,549),(1.88,44),(-1.88,44),(pi,44)]:
        previous = None
        for drop,lift in [(31,-1),(30,.8),(28,1.6),(26,1.8),(18,2.8),(11,2.9),(4,2.1),(1,1.8),(0,.6),(1,-1.5)]:
            ring = []
            for width,r in [(-3.55,-1.2),(-3.45,.1),(-2.9,.4),(-2.5,.05),(0,.25),(2.5,.05),(2.9,.4),(3.45,.1),(3.55,-1.2)]:
                theta = angle+width/73
                pos = band(theta,drop,lift*(.46 if abs(angle)>1 else .75)+r)
                # Re-use the loop weave on the reverse face, avoiding the
                # centre seam of the photographic back panel.
                ring.append((pos,{'Hips':1},((centre+width*1.16)/1024,(1+drop*1.61)/1024)))
            previous = loops.row(ring,'loops',previous)
    tabs = panel(loops,['loops'],'05  Belt loops')
    sub = tabs.modifiers.new('Round the folded tape','SUBSURF')
    sub.levels = sub.render_levels = 1
    export(tabs,src)
    # Recessed two-step metal tack button, lying on the tilted fly.
    p = band(.058,9,1.2)
    n = Vector((.052,-1,.14)).normalized()
    for radius,height,lift,finish in [(4.95,1.65,0,'buttonEdge'),(4.24,1.12,.82,'button')]:
        bm = bmesh.new()
        bmesh.ops.create_cone(bm,cap_ends=True,cap_tris=False,segments=32,radius1=radius*.001,
                              radius2=radius*.001,depth=height*.001)
        bmesh.ops.bevel(bm,geom=list(bm.edges),offset=.00034,segments=3,affect='EDGES')
        if finish=='button':
            # Roll a raised lip and a shallow recess into the exposed face.
            for width,depth in [(.00048,.00007),(.00031,-.00032),(.00032,.00009)]:
                top = max((f for f in bm.faces if len(f.verts)>12),key=lambda f:f.calc_center_median().z)
                bmesh.ops.inset_individual(bm,faces=[top],thickness=width,depth=depth,use_even_offset=True)
        bmesh.ops.rotate(bm,verts=list(bm.verts),cent=(0,0,0),matrix=n.to_track_quat('Z','Y').to_matrix())
        bmesh.ops.translate(bm,verts=list(bm.verts),vec=.001*(Vector((p[0],-p[2],p[1]))+lift*n))
        data = bpy.data.meshes.new(finish)
        bm.to_mesh(data)
        bm.free()
        obj = make_object('06  '+finish,data)
        data.materials.append(material(finish))
        obj.vertex_groups.new(name='Hips').add(list(range(len(data.vertices))),1,'REPLACE')
        export(obj,src)


def refine_jeans(src):
    # Blender bmesh smoothing pass in-place on the denim panel (preserving exact
    # vertex count & order so jeans-seat.bin stays byte-for-byte compatible).
    # Softens the crotch-to-thigh transition and under-glute contour for clean
    # squats, kicks and hip motion without disturbing waistband or belt loops.
    tris = src.parts.get('denim')
    if not tris:
        return
    denim_verts = sorted({v for tri in tris for v in tri})
    local = {v: i for i, v in enumerate(denim_verts)}
    mesh = bpy.data.meshes.new('DenimRefine')
    coords = [(src.points[v][0]*.001, -src.points[v][2]*.001, src.points[v][1]*.001) for v in denim_verts]
    faces = [(local[a], local[b], local[c]) for a, b, c in tris]
    mesh.from_pydata(coords, [], faces)
    bm = bmesh.new()
    bm.from_mesh(mesh)
    bm.verts.ensure_lookup_table()
    # Never move the unwelded UV-seam boundary vertices (especially the x=0 front/back
    # centre seam where left and right panels meet), so the centre seam stays 100% closed.
    smooth_verts = [v for v in bm.verts
                    if not v.is_boundary and abs(v.co.x) > .003 and (
                        (.585 < v.co.z < .638 and abs(v.co.x) < .052)
                        or (.590 < v.co.z < .658 and v.co.y > .020 and abs(v.co.x) < .090)
                    )]
    if smooth_verts:
        for _ in range(2):
            bmesh.ops.smooth_vert(bm, verts=smooth_verts, factor=.24,
                                  use_axis_x=True, use_axis_y=True, use_axis_z=True)
    bm.to_mesh(mesh)
    bm.free()
    for i, v in enumerate(denim_verts):
        co = mesh.vertices[i].co * 1000
        src.points[v] = (co.x, co.z, -co.y)
    bpy.data.meshes.remove(mesh)
    print('Blender refined jeans:', len(smooth_verts), 'crotch/glute vertices smoothed')


def finish(src,name):
    if name=='tee':
        finishes = ['cotton','binding','thread','armhole','fray']
        obj = panel(src,finishes,'01  Cropped tee')
        sew_jersey(obj,cropped=True)
        sculpt(obj)
        panel(src,['skin','midriff'],'02  Neck, arms and waist')
        extract(src,finishes)
        export(obj,src)
    if name=='jeans':
        refine_jeans(src)
        panel(src,['denim'],'03  Straight denim')
        panel(src,['skin'],'04  Ankles')
    if name=='mary-janes':
        panel(src,list(src.parts),'07  Mary Janes')
    if name=='bare-legs':
        legs = panel(src,['bareLeg'],'11  Bare legs')
        sub = legs.modifiers.new('Smooth calves','SUBSURF')
        sub.levels = sub.render_levels = 1
        sub.uv_smooth = 'PRESERVE_BOUNDARIES'
        extract(src,['bareLeg'])
        export(legs,src)
    if name=='socks':
        socks_obj = panel(src,['sockRib'],'12  Crew socks')
        sub = socks_obj.modifiers.new('Smooth socks','SUBSURF')
        sub.levels = sub.render_levels = 1
        sub.uv_smooth = 'PRESERVE_BOUNDARIES'
        extract(src,['sockRib'])
        export(socks_obj,src)


def save(path, active='01  Cropped tee', height=.74, distance=.72):
    scene = bpy.context.scene
    scene.world = bpy.data.worlds.new('Studio')
    scene.world.color = (.18,.18,.18)
    shirt = bpy.data.objects[active]
    bpy.context.view_layer.objects.active = shirt
    shirt.select_set(True)
    for screen in bpy.data.screens:
        for area in screen.areas:
            if area.type=='VIEW_3D':
                space = area.spaces.active
                space.shading.color_type = 'TEXTURE'
                space.region_3d.view_location = (0,0,height)
                space.region_3d.view_distance = distance
                space.region_3d.view_rotation = (Vector((-.38,1,-.11))).to_track_quat('-Z','Y')
    bpy.ops.wm.save_as_mainfile(filepath=str(path.resolve()),compress=True)
