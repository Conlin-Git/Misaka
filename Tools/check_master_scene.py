"""Reopen a delivered master and check its drivers with the app snapshots."""
from pathlib import Path
import sys

import bpy
import numpy as np
from bake_body import AXIS


def verify(root, scans):
    bpy.ops.wm.open_mainfile(filepath=str(root/'Misaka-Master.blend'))
    scene = bpy.context.scene
    rig = bpy.data.objects['Rig']
    assert all(im.packed_file for im in bpy.data.images if im.source == 'FILE')
    assert len(rig.data.bones) == 91
    for look, action, t in [(0,'Run',5), (3,'SideSit',169), (1,'Air_Squat',24),
                            (2,'Crouch_Idle_02_Looking_Around',82), (5,'Air_Squat',24), (4,'Jump',30)]:
        rig['Outfit'] = look
        rig.animation_data.action = bpy.data.actions[action]
        rig.update_tag()
        scene.frame_set(t+1)
        bpy.context.view_layer.update()
        deps = bpy.context.evaluated_depsgraph_get()
        meshes = [o for o in scene.objects if o.type == 'MESH' and not o.hide_render]
        assert meshes and all(o.name.startswith(str(look)+' ') for o in meshes)
        assert any('Shoes' in o.name for o in meshes) and any('Tops' in o.name for o in meshes)
        if look == 0:
            assert any('Run' in o.name for o in meshes)
        if action == 'SideSit':
            assert abs(rig['Seat']+rig['Inhale']-1) < .0001
        if look in (1,2,5):
            obj = next(o for o in meshes if 'Bottoms' in o.name)
            tag = obj['source']
            uv = np.empty((len(obj.data.loops),2),'f')
            obj.data.uv_layers.active.data.foreach_get('uv',uv.ravel())
            height = np.zeros(len(obj.data.vertices))
            height[[l.vertex_index for l in obj.data.loops]] = 750-635*(1-uv[:,1])
            use = (height > 460) & (height <= 724)
            inside = (height[use] >= 545) & (height[use] <= 708)
            raw = np.memmap(scans/(tag+'-'+action+'.bin'),'<f4','r').reshape(-1,use.sum()+4,4)
            points = np.empty((len(obj.data.vertices),3),'f')
            obj.evaluated_get(deps).data.vertices.foreach_get('co',points.ravel())
            delta = np.linalg.norm((points[use] @ AXIS)-raw[t,4:,:3],axis=1)[inside]
            print(tag, action, 'sampled rear panel error mm', delta.max()*1000, flush=True)
            assert delta.max() < .00005
        scene.render.resolution_percentage = 70
        scene.cycles.samples = 6
        scene.render.filepath = str(root/f'look-{look}.png')
        bpy.ops.render.render(write_still=True)
    print('PASS')


if __name__ == '__main__':
    verify(*(Path(a).resolve() for a in sys.argv[1:]))
