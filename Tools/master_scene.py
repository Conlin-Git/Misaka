"""Editable Blender assembly and runtime-derived actions for bake_body.py."""
import json
import plistlib

import bpy
import numpy as np
from mathutils import Matrix, Vector
from bake_body import AXIS, activate, array, read, surface


def make_armature(collection, rig, rest):
    bones = bpy.data.armatures.new('Misaka')
    obj = bpy.data.objects.new('Rig', bones)
    collection.objects.link(obj)
    activate(obj)
    bpy.ops.object.mode_set(mode='EDIT')
    created = []
    for i, (name, transform) in enumerate(zip(rig['names'], rest)):
        b = bones.edit_bones.new(name or 'EyeDriver')
        p = AXIS @ transform[:3, 3]
        b.head = p
        b.tail = p+[0, .02, 0]
        # Strip FBX unit scale while preserving bone roll and basis.
        rot = Matrix((AXIS @ transform[:3, :3]).tolist()).normalized().to_4x4()
        rot.translation = Vector(p)
        b.matrix = rot
        distances = [np.linalg.norm(transform[:3, 3]-rest[j, :3, 3])
                     for j, parent in enumerate(rig['parent']) if parent == i]
        b.length = max(.009, min(.14, max(distances, default=.018)))
        b['palette'] = i
        created.append(b)
    for i, parent in enumerate(rig['parent']):
        if parent >= 0:
            created[i].parent = created[parent]
    bpy.ops.object.mode_set(mode='OBJECT')
    obj.data.display_type = 'STICK'
    obj.show_in_front = False
    return obj


def bind_mesh(obj, rig, joints, weights):
    obj.parent = rig
    groups = {i:obj.vertex_groups.new(name=b.name) for b in rig.data.bones for i in [b['palette']]}
    for v, js, ws in zip(obj.data.vertices, joints.tolist(), weights.tolist()):
        for j, w in zip(js, ws):
            if w > 0:
                groups[j].add([v.index], w, 'REPLACE')
    mod = obj.modifiers.new('Shared skin', 'ARMATURE')
    mod.object = rig
    for p in obj.data.polygons:
        p.use_smooth = True




def material(name, resources, layer):
    # The school atlas is also used on the face, limbs and shoes. Keep the
    # weave on the clothing slots, as in the assembled SceneKit panels.
    uniform = name in ('school', 'uniform')
    woven = uniform and layer in ('Tops', 'Bottoms', 'Socks')
    key = name + ' cloth' if woven else name
    if key in bpy.data.materials:
        return bpy.data.materials[key]
    mat = bpy.data.materials.new(key)
    mat.use_nodes = True
    shader = mat.node_tree.nodes.get('Principled BSDF')
    textures = dict(school='school.jpg', uniform='../uniform.jpg',
                    cotton='cotton.png', binding='cotton.png', armhole='cotton.png', thread='cotton.png',
                    ivory='ivory.png', fleece='fleece.png', denim='denim.jpg', loops='denim.jpg')

    def texture(file, y):
        node = mat.node_tree.nodes.new('ShaderNodeTexImage')
        node.image = bpy.data.images.load(str((resources/'Clothing'/file).resolve()), check_existing=True)
        if name in ('denim', 'loops', 'fleece'):
            # v=0 is the waistband. Never wrap the cuff over its top edge.
            node.extension = 'EXTEND'
        node.location = (-740, y)
        return node

    if name in textures:
        atlas = textures[name]
        color = texture(atlas, 300).outputs['Color']
        links = mat.node_tree.links
        if woven:
            mix = mat.node_tree.nodes.new('ShaderNodeMixRGB')
            mix.location = (-330, 220)
            mix.blend_type = 'MULTIPLY'
            mix.inputs[0].default_value = 1
            links.new(color, mix.inputs[1])
            links.new(texture('uniform-weave.png', -10).outputs['Color'], mix.inputs[2])
            color = mix.outputs['Color']
        elif not uniform:
            relief = texture(atlas.rsplit('.', 1)[0]+'-normal.png', -10)
            relief.image.colorspace_settings.name = 'Non-Color'
            normal = mat.node_tree.nodes.new('ShaderNodeNormalMap')
            normal.location = (-330, -90)
            links.new(relief.outputs['Color'], normal.inputs['Color'])
            links.new(normal.outputs['Normal'], shader.inputs['Normal'])
        links.new(color, shader.inputs['Base Color'])
    else:
        colors = dict(waistband='4a413a', schoolLining='ecebea', patent='32292a', piping='3b3133',
                      rubber='292529', sole='0f0e11', lining='231d1d',
                      stitch='645456', welt='1d1c21', edge='302f33', silver='b4ada4', button='ae9888',
                      buttonEdge='775e4a', sockRib='e7e4e1', drawcord='b7bfd5', tip='c7c8d6', cordEye='6b7895')
        rgb = tuple((v/255)**2.2 for v in bytes.fromhex(colors.get(name, 'ebbfaa')))
        mat.diffuse_color = (*rgb, 1.)
        shader.inputs['Base Color'].default_value = mat.diffuse_color
    shader.inputs['Roughness'].default_value = .23 if name == 'patent' else .62
    if woven or name == 'schoolLining' or (name in textures and not uniform):
        shader.inputs['Roughness'].default_value = .78
        shader.inputs['Sheen Weight'].default_value = .10
    if name in ('silver', 'button', 'eyelet'):
        shader.inputs['Metallic'].default_value = .65
    return mat


def driver(owner, field, controller, expression, *props):
    d = owner.driver_add(field).driver
    for key in props:
        v = d.variables.new()
        v.name = key
        v.type = 'SINGLE_PROP'
        v.targets[0].id = controller
        v.targets[0].data_path = f'["{key}"]'
    d.expression = expression


def groups(piece):
    parts = [(part['name'], array(part['faces'], 3, '<u4')) for part in piece['parts']]
    layer = ['Body Render','Tops','Bottoms','Socks','Shoes'][piece['layer']]
    if piece['layer'] or piece['source'] != 'school':
        yield layer, parts
        return
    # Partition the imported head by bone influence, preserving all UV
    # splits and the original eye/fringe weights. No new face is generated.
    name, faces = parts[0]
    j = array(piece['joints'], 4, '<u2')
    w = array(piece['weights'])
    hair = (w*np.isin(j, [7,81,82,83])).sum(axis=1)
    head = (w*np.isin(j, [5,7,80,81,82,83])).sum(axis=1)
    category = np.zeros(len(faces), dtype=int)
    category[head[faces].mean(1) > .22] = 1
    category[hair[faces].max(1) > .0001] = 2
    for i, title in enumerate(['Body Render', 'Face', 'Hair']):
        yield title, [(name, faces[category == i])]


def panel(piece, layer, parts, look, rig, ctrl, collections, resources, corrections, tree, running):
    faces = np.vstack([tri for _, tri in parts])
    ids, local = np.unique(faces, return_inverse=True)
    points = array(piece['positions'])[ids, :3]
    tag = piece['source'].replace('otoha-', '')
    name = f'{look} {layer} • {tag}'+(' • Run' if running else '')
    obj = surface(name, collections[layer], points, local.reshape(-1, 3).tolist())
    obj['source'] = piece['source']
    mesh = obj.data
    uv = array(piece['uv'], 2)[ids].copy()
    if piece['source'] != 'school':
        uv[:, 1] = 1-uv[:, 1]
    mesh.uv_layers.new(name='Atlas').data.foreach_set('uv', uv[local.ravel()].ravel())
    # Keep correspondence for later rest-fit edits and contact diagnostics.
    mesh.attributes.new('source_vertex', 'INT', 'POINT').data.foreach_set(
        'value', array(piece['ids'], 1, '<i4')[ids].ravel())
    if piece['layer'] and not running:
        hits = [tree.find_nearest(v) for v in points]
        distance = np.array([np.dot(v-np.array(hit), n) for v,(hit,n,_,_) in zip(points, hits)], 'f')
        mesh.attributes.new('form_gap_m', 'FLOAT', 'POINT').data.foreach_set('value', distance)
        mesh.attributes.new('form_triangle', 'INT', 'POINT').data.foreach_set(
            'value', np.array([i for _,_,i,_ in hits], '<i4'))
    for i, (finish, _) in enumerate(parts):
        if finish == 'school' and layer == 'Bottoms' and i == 1:
            # Earlier exports left both school material slots unnamed.
            finish = 'schoolLining'
        elif finish == 'school' and look in (1,2,5):
            finish = 'uniform'
        mesh.materials.append(material(finish, resources, layer))
    indices = np.concatenate([np.full(len(f), i, '<i4') for i, (_, f) in enumerate(parts)])
    mesh.polygons.foreach_set('material_index', indices)
    joint = array(piece['runJoints' if running else 'joints'], 4, '<u2')[ids]
    weights = array(piece['runWeights' if running else 'weights'])[ids].copy()
    if layer == 'Body Render':
        edits = corrections.get(piece['source'], {})
        for v, p in enumerate(points):
            row = edits.get(tuple(p))
            if not row:
                continue
            a, b, delta = row
            js = joint[v].tolist()
            if a in js and b in js:
                a, b = js.index(a), js.index(b)
                if weights[v, a]+weights[v, b] >= .999999:
                    delta = np.clip(delta, -weights[v, a], weights[v, b])
                    weights[v, a] += delta
                    weights[v, b] -= delta
    bind_mesh(obj, rig, joint, weights)
    mesh.normals_split_custom_set_from_vertices((array(piece['normals'])[ids, :3] @ AXIS.T).tolist())
    for prop, key in [('bend','Bend'), ('seat','Seat'), ('seat','Inhale')]:
        if prop not in piece or running:
            continue
        target = array(piece[prop]).reshape(-1, len(piece['positions'])//16, 4)[int(key == 'Inhale'), ids, :3]
        if np.max(abs(target-points)) < 1e-7:
            continue
        if not mesh.shape_keys:
            obj.shape_key_add(name='Basis')
            collections['CorrectiveShapes'].objects.link(obj)
        shape = obj.shape_key_add(name=key)
        shape.data.foreach_set('co', (target @ AXIS.T).astype('f').ravel())
        driver(shape, 'value', rig, key, key)
    props = ['Outfit']
    condition = f'Outfit != {look}'
    if 'runWeights' in piece:
        props.append('Running')
        condition += ' or Running < 0.5' if running else ' or Running >= 0.5'
    for key in ('hide_render', 'hide_viewport'):
        driver(obj, key, ctrl, condition, *props)
    return obj


def lower_keys(source, fitted, folder, rig, collections):
    """Map the evaluated rear panels back through each blended skin matrix.
    Preserve the fitted waist and taper the sampled section into the live leg.
    Each action explicitly zeros the other clip's keys on playback.
    """
    from body_motion import records
    from bake_body import ramp
    spec, poses, clips = records(fitted)
    channels = []
    for name, stations in [('Air_Squat',[0,8,12,16,19,22,24,27,30,33,36,40,46,56]),
                           ('Crouch_Idle_02_Looking_Around', [0,15,30,46,64,82,100,120,140,161,175])]:
        clip = next(c for c in clips if c['name'] == name)
        for i, t in enumerate(stations):
            prop = f'Panel_{len(channels):02d}'
            rig[prop] = 0.
            rig.id_properties_ui(prop).update(min=0., max=1.)
            channels.append((prop, name, t, clip['start']+t))
            for action in bpy.data.actions:
                fc = action.fcurves.new(data_path='["'+prop+'"]', index=0)
                keys = [(1,0)]
                if action.name == name:
                    keys = [(u+1, int(u == t)) for u in stations[max(i-1, 0):i+2]]
                for frame, value in keys:
                    fc.keyframe_points.insert(frame, value).interpolation = 'LINEAR'
                fc.update()
    for look in [1,2,5]:
        piece = next(m for m in read(source/f'look{look}.bin') if m['layer'] == 2)
        tag = piece['source']
        obj = next(o for o in collections['Bottoms'].objects if o.name.startswith(str(look)+' '))
        uv = array(piece['uv'], 2)
        height = 750-635*uv[:, 1]
        use = (height > 460) & (height <= 724)
        chart = np.fromfile(folder/(tag+'.uv'), '<f4').reshape(-1, 2)
        assert np.array_equal(uv[use], chart)
        p = array(piece['positions'])[:, :3]
        joints = array(piece['joints'], 4, '<u2')[use]
        weights = array(piece['weights'])[use]
        fade = ramp(height[use], 475, 541)*(1-ramp(height[use], 709, 723))
        data = {name:np.memmap(folder/(tag+'-'+name+'.bin'), '<f4', 'r').reshape(-1,len(chart)+4,4)
                for name in set(c[1] for c in channels)}
        obj.shape_key_add(name='Basis')
        collections['CorrectiveShapes'].objects.link(obj)
        for prop, name, t, frame in channels:
            # Inverse skinning is evaluated at the same frame as the Swift
            # pose. Never use world-space points directly as a shape key.
            matrix = np.einsum('ij,ijkl->ikl', weights, poses[frame,joints,:3]).astype(float)
            goal = data[name][t,4:,:3]-matrix[:,:,3]
            local = np.linalg.solve(matrix[:,:,:3], goal[:,:,None])[:,:,0]
            assert np.isfinite(local).all() and abs(local).max() < 2
            target = p.copy()
            target[use] += (local-p[use])*fade[:,None]
            key = obj.shape_key_add(name=f'{name}.{t:03d}')
            key.data.foreach_set('co', (target @ AXIS.T).astype('f').ravel())
            driver(key, 'value', rig, prop, prop)
    for action in bpy.data.actions:
        action.update_tag()


def animation(source, armature, spec):
    """Convert world skin palettes into local Blender animation channels.
    Use actual edit-bone matrices so the FBX rest orientation cancels out.
    """
    from body_motion import records
    _, poses, clips = records(source)
    names = [n or 'EyeDriver' for n in spec['names']]
    bind = np.array([np.array(armature.data.bones[name].matrix_local) for name in names])
    parent = spec['parent']
    axis = np.eye(4)
    axis[:3, :3] = AXIS
    animation = armature.animation_data_create()
    scene = bpy.context.scene
    scene.render.fps = 30
    scene.frame_start = 1
    checks = {}
    for clip in clips:
        name, start, count = clip['name'], clip['start'], clip['frames']
        if name not in ('Run', 'SideSit', 'Jump', 'Air_Squat', 'Twist_Dance', 'Roundhouse_Kick',
                        'VendingKick', 'Breakdance_1990', 'Crouch_Idle_02_Looking_Around'):
            continue
        action = bpy.data.actions.new(name)
        action.use_fake_user = True
        action.use_frame_range = True
        action.frame_start = 1
        action.frame_end = count

        def add(path, index, values):
            curve = action.fcurves.new(data_path=path, index=index)
            keys = curve.keyframe_points
            keys.add(count)
            keys.foreach_set('co', np.column_stack((np.arange(1, count+1), values)).astype('f').ravel())
            for key in keys:
                key.interpolation = 'LINEAR'
            curve.update()

        world = axis @ poses[start:start+count].astype(float) @ axis.T @ bind
        for j, bone in enumerate(names):
            if bone.endswith('_Prop'):
                continue
            k = parent[j]
            relative = np.linalg.inv(bind[j])
            if k >= 0:
                relative = relative @ bind[k] @ np.linalg.inv(world[:, k])
            local = relative @ world[:, j]
            keys = []
            for m in local:
                position, q, scale = Matrix(m.tolist()).decompose()
                if keys and np.dot(q, keys[-1][3:7]) < 0:
                    q.negate()
                keys.append((*position, *q, *scale))
            keys = np.array(keys)
            prefix = armature.pose.bones[bone].path_from_id()
            for field, offset, size in [('location',0,3), ('rotation_quaternion',3,4), ('scale',7,3)]:
                for i in range(size):
                    add(prefix+'.'+field, i, keys[:, offset+i])
        for i, prop in enumerate(['Bend','Seat','Inhale','Running']):
            add(f'["{prop}"]', 0, array(clip['controls'])[:, i])
        animation.action = action
        error = 0.
        for t in [0, count//2, count-1]:
            scene.frame_set(t+1)
            actual = np.array([np.array(armature.pose.bones[n].matrix) for n in names])
            check = [i for i, n in enumerate(names) if not n.endswith('_Prop')]
            error = max(error, float(abs(actual[check]-world[t, check]).max()))
        checks[name] = dict(frames=count, maxMatrixError=error)
        print('Blender', name, count, error)
        assert error < 1e-4
    # Default to a fully clothed bind pose. Use the Action Editor to preview.
    animation.action = None
    for b in armature.pose.bones:
        b.matrix_basis = Matrix.Identity(4)
    for prop in ['Bend','Seat','Inhale','Running']:
        armature[prop] = 0.
    scene.frame_set(1)
    scene.frame_end = max(c['frames'] for c in checks.values())
    return checks


def setup(collection, armature):
    scene = bpy.context.scene
    scene.unit_settings.system = 'METRIC'
    scene.unit_settings.length_unit = 'METERS'
    scene.world = bpy.data.worlds.new('Studio')
    scene.world.color = (.4, .43, .52)
    scene.render.engine = 'CYCLES'
    scene.cycles.samples = 4
    scene.cycles.use_denoising = True
    scene.view_settings.view_transform = 'Standard'
    scene.render.resolution_x = 640
    scene.render.resolution_y = 900
    scene.render.resolution_percentage = 100
    for name, x, y, z, power in [('Camera', .8, -3.7, 1., 0), ('Key', -1., -2., 2.3, 64), ('Fill', 2., 1., 2., 50)]:
        data = bpy.data.lights.new(name, 'AREA') if power else bpy.data.cameras.new(name)
        obj = bpy.data.objects.new(name, data)
        collection.objects.link(obj)
        obj.location = (x,y,z)
        obj.rotation_euler = (Vector((0.,0.,.6))-obj.location).to_track_quat('-Z','Y').to_euler()
        if power:
            data.energy = power
            data.shape = 'DISK'
            data.size = 2.
        else:
            data.type = 'ORTHO'
            data.ortho_scale = 1.36
            scene.camera = obj
        obj.hide_set(True)
    activate(armature)
    for screen in bpy.data.screens:
        for area in screen.areas:
            if area.type == 'VIEW_3D':
                view = area.spaces.active
                view.region_3d.view_location = (0., 0., .59)
                view.region_3d.view_distance = 1.65
                view.region_3d.view_rotation = (Vector((0.,0.,.59))-scene.camera.location).to_track_quat('-Z','Y')
                view.region_3d.view_perspective = 'ORTHO'
                view.overlay.show_relationship_lines = False
                view.overlay.show_bones = False
                view.shading.color_type = 'TEXTURE'
    bpy.data.texts.new('使用说明').write(
        '选择 Rig，在自定义属性中修改 Outfit。0 校服，1 短袖牛仔，2 长上衣运动裤，3 短袖校裙，4 长上衣校裙，5 背心牛仔。\n'
        'Outfit 6 隐藏所有成衣。在大纲视图单独显示 Body Master 做版，Collision 用于检查间隙。\n'
        '在动作编辑器选择剪辑。发束和校裙使用应用采样。长裤的下蹲后片按关键帧回放，膝、踝和侧坐以应用实时解算为准。\n'
        '衣物的 form_gap_m 和 form_triangle 分别记录静止时到白模的有向投影距离和对应三角形，负值请结合遮挡与缝边检查。\n')


def build_scene(source, output, resources, collections, armature, rig, fitted, squats):
    from mathutils.bvhtree import BVHTree
    package = plistlib.loads((output/'body-master.bin').read_bytes()[32:])
    corrections = {}
    for row in package['corrections']:
        edits = corrections.setdefault(row['source'], {})
        for x, y, z, delta in array(row['edits']):
            edits[(x, y, z)] = row['joint'], row['parent'], delta
    body = package['master']
    tree = BVHTree.FromPolygons(array(body['positions'], 3).tolist(),
                                array(body['triangles'], 3, '<u4').tolist(), all_triangles=True)
    armature['Outfit'] = 0
    armature.id_properties_ui('Outfit').update(min=0, max=6, description='成衣预设，6 隐藏全部成衣')
    for prop in ['Bend','Seat','Inhale','Running']:
        armature[prop] = 0.
        armature.id_properties_ui(prop).update(min=0., max=1.)
    checks = animation(fitted, armature, rig)
    (output/'blender-actions.json').write_text(json.dumps(checks, indent=2))
    for look in range(6):
        for piece in read(source/f'look{look}.bin'):
            for layer, parts in groups(piece):
                for running in ([False, True] if 'runWeights' in piece else [False]):
                    panel(piece, layer, parts, look, armature, armature, collections, resources, corrections, tree, running)
        print('Outfit', look)
    if squats:
        lower_keys(source, fitted, squats, armature, collections)
    setup(collections['Validation'], armature)
    bpy.context.view_layer.update()
    bpy.context.scene.cycles.samples = 16
    bpy.ops.file.pack_all()
    bpy.context.preferences.filepaths.save_version = 0
    bpy.ops.wm.save_as_mainfile(filepath=str(output/'Misaka-Master.blend'), compress=True)
    bpy.context.scene.render.filepath = str(output/'Studio.png')
    bpy.ops.render.render(write_still=True)
