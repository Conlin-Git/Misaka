"""Blender 4.5 sewing and finishing for the two lounge garments.

Run via tailor.py --lounge. The upper block provides the neck/arm joins, the
trouser block the 64-column grid used by the pose solver. Units here are mm.
"""
from math import pi, sin, cos, exp, atan2
import plistlib

import bpy
import numpy as np
from mathutils import Vector

import finish_clothing as sewing


def ease(x, a, b):
    t = min(1., max(0., (x-a)/(b-a)))
    return t*t*(3-2*t)


def bell(x, width):
    return exp(-(x/width)**2)


def crease(x, width):
    return .72*bell(x-width, width*1.5) - bell(x, width*.72)


def textile(folder, name, rgb, shade):
    """Knit repeat, irregular yarn and the seam/occlusion map in pattern space."""
    h, w = shade.shape
    y, x = np.ogrid[:h, :w]
    rng = np.random.default_rng(971)
    shade += .006*np.cos(x*2.2+.7*np.sin(.88*y)) + .004*np.sin(2.73*y)
    shade += rng.normal(0, .014, (h,w)) + rng.normal(0,.003,(1,w))
    pixels = np.ones((h,w,4), 'f')
    pixels[:,:,:3] = np.clip(shade[::-1,:,None]*np.asarray(rgb)/255,0,1)
    image = bpy.data.images.new(name, width=w, height=h, alpha=False)
    image.pixels.foreach_set(pixels.ravel())
    image.filepath_raw = str((folder/(name+'.png')).resolve())
    image.file_format = 'PNG'
    image.save()
    image.pack()
    mat = sewing.material(name)
    mat.diffuse_color = tuple((k/255)**2.2 for k in rgb)+(1,)
    nodes = mat.node_tree
    tex = nodes.nodes.new('ShaderNodeTexImage')
    tex.image = image
    tex.location = (-510,300)
    shader = nodes.nodes['Principled BSDF']
    nodes.links.new(tex.outputs['Color'],shader.inputs['Base Color'])
    shader.inputs['Roughness'].default_value = .86
    shader.inputs['Sheen Weight'].default_value = .12
    return mat


def stitch(d, length):
    # Shallow groove flanked by raised, interrupted thread.
    thread = .66+.34*np.cos(2*pi*length/2.6)
    return (-.125*np.exp(-(d/.46)**2)+.072*thread*np.exp(-((d-.57)/.39)**2)
            -.045*np.exp(-(d/1.55)**2))


def cotton_map(folder):
    h,w = 1024,2048
    v,u = np.ogrid[:h,:w]
    a = ((u+.5)/w-.5)*2*pi
    y = ((v+.5)/h-.025)*410
    body = y<290
    side = (abs(a)-pi/2)*58
    shade = 1 + body*(stitch(side,y)*np.clip((192-y)/18,0,1)
                    + stitch(y-8,a*78) + .48*stitch(y-9.5,a*78)
                    + .73*stitch(y-268,a*48))
    shade -= .09*np.exp(-((y-2)/2.4)**2)
    shade -= .075*np.exp(-((y-266)/2.8)**2)
    shade -= .10*np.exp(-((y-198)/22)**2-(side/30)**2)
    shade += .027*np.sin(a*155)*np.clip((y-270)/3,0,1)*body
    # Self-shadow at the foot of each crease follows the same grain as
    # the sculpt. Broaden the penumbra on the belly, where the cloth hangs free.
    def hollow(d, width, strength):
        return strength*(.30*np.exp(-((d/width-1.35)/1.3)**2)-np.exp(-(d/width)**2))
    sn, cs = np.sin(a), np.cos(a)
    xx = sn*80
    hem = 680+59*np.maximum(0,cs)**3.4
    height = np.where(y<178,hem+(858-hem)*y/178,680+y)
    free = np.clip((y-7)/12,0,1)*np.clip((258-y)/28,0,1)
    front = free*np.clip(cs*3,0,1)
    back = free*np.clip(-cs*3,0,1)
    shade += free*hollow(abs(xx)-46-.105*(height-791)-4*sn,7,.073)*np.exp(-((height-823)/76)**2)
    shade += free*hollow(abs(xx)-62+.12*(height-887),4,.081)*np.exp(-((height-891)/37)**2)
    shade += front*hollow(xx-18-.45*(height-752),9,.106)*np.exp(-((height-779)/50)**2)
    shade += front*hollow(height-756+.52*xx-4*np.sin(.09*xx),6,.069)*np.exp(-((xx+40)/30)**2)
    shade += front*hollow(height-763+.74*xx,6,.088)*np.exp(-((xx-59)/29)**2)
    shade += back*hollow(height-715-.48*xx-.002*xx*xx,6,.128)*np.exp(-((xx-24)/44)**2)
    shade += back*hollow(height-729+.40*xx,6,.081)*np.exp(-((xx+40)/23)**2)
    shade += back*hollow(height-706-.09*xx,6,.065)*np.exp(-((xx+4)/51)**2)
    shade -= .025*np.exp(-((y-265)/5)**2)*np.cos(14*a)
    # Compression where the jersey turns under the elastic.
    tuck = np.clip((.62-abs(a-.03))/.38,0,1)
    shade += tuck*(hollow(y-25-3*np.sin(9*a),4.5,.19)
                   +hollow(y-34+21*a,3.7,.068)*np.exp(-((a-.25)/.23)**2)
                   +hollow(y-42+33*a,5,.079)*np.exp(-((a+.19)/.28)**2))
    shade += free*hollow(abs(a)-.27-.004*(y-31),.066,.086)*np.exp(-((y-37)/19)**2)
    # Sleeve chart, separate grain and dropped shoulder seam.
    t = y-305
    shade += (1-body)*(.038*np.cos(5*a+.022*t)+.016*np.sin(7*a+.02*t))*np.clip(t/30,0,1)
    shade += (1-body)*(.63*stitch(t-39,a*35)+stitch(t-72,a*35)+.48*stitch(t-73.6,a*35))
    shade -= .095*np.exp(-((t-81)/2.3)**2)
    # Embroidered ringed planet and two tiny stars on the wearer's left.
    # Work in a small local patch so sub-mm threads survive mip filtering.
    sl = np.s_[455:650, 1080:1370]
    X,Y = np.meshgrid((a[0]*77-.60*77)[sl[1]],(y[:,0]-216)[sl[0]])
    x,z = X*.91-Y*.415, X*.415+Y*.91
    def outline(d):
        return -.32*np.exp(-(d/.37)**2)+.095*np.exp(-((d-.48)/.38)**2)
    radius = np.hypot(x,z)
    mark = outline(radius-5.8)
    ellipse = np.hypot(x/13.1,z/2.35)
    mark += outline((ellipse-1)*2.9)*((z<0)|(radius>5.75))
    mark += .62*outline(radius-4.8)*(z>0)
    for px,py,r in [(10,6.1,2.7),(15,3.8,1.3),(-9,4,1.1),(-2,2,1.45)]:
        d = (np.sqrt(abs(X-px)) + np.sqrt(abs(Y-py)))**2
        mark += outline((d-r)*.56)
    shade[sl] += mark*(.87+.13*np.cos(6.7*x+2*z))
    textile(folder,'ivory',(239,220,208),shade)


def fleece_map(folder):
    size = 2048
    v,u = np.ogrid[:size,:size]
    left = u>=size/2
    col = (((u+.5)*1024/size)%512-.5)*64/511
    h = 750-635*(v+.5)/size
    # Distances measured along the panel. The fly only runs above the fork.
    s = col*5
    front = np.minimum(col,64-col)*5
    rear = (32-col)*5
    shade = 1 + stitch(s-80,h)*.8 + stitch(s-240,h)*.67
    shade += (stitch(front,h)+stitch(rear,h)) * np.clip((h-613)/8,0,1)
    # Elastic casing with two rows of lockstitch and narrow shirring.
    band = np.clip((h-723)/2,0,1)
    shade += stitch(h-725,s)+.9*stitch(h-736,s)+stitch(h-746.8,s)
    gathers = 2*pi*s/5.5 + .9*np.sin(s*.67+h*.21) + .4*np.cos(h*.45)
    shade += band*(.055*np.cos(gathers)-.107*np.maximum(0,np.sin(gathers))**5-.044)
    shade -= .10*np.exp(-((h-722)/4)**2)
    shade += .33*stitch(h-123,s)+stitch(h-127,s)+stitch(h-116,s)
    shade += np.clip((129-h)/2,0,1)*(.052*np.cos(s*.47)-.075)
    # Scoop openings, double topstitch and the curved base of each pocket.
    opening = s-(38+.31*(728-h)+.0018*(728-h)**2)
    line = (h>635)&(h<724)&(s<80)
    shade += line*(stitch(opening,h)+.7*stitch(opening+3.2,h)-.102*np.exp(-((opening-1.8)/2)**2))
    base = h-579-.005*(s-32)**2
    shade += (stitch(base,s)+.64*stitch(base-2.4,s))*np.clip((s-23)/8,0,1)*(s<80)
    # Two pentagonal patch pockets. Only the left thigh has a utility pocket.
    for x,y,hw,hh,tip,mask in [(rear-42,h-650,25,31,7,True),
                               (s-96,h-479,29,54,0,left)]:
        d = np.maximum(abs(x)-hw,np.maximum(y-hh,-y-hh+tip*abs(x)/hw))
        shade += mask*(stitch(d,x+y)+.74*stitch(d+2.5,x+y)
                       -.085*np.exp(-((d-1.3)/1.7)**2)+.018*(d<0))
        shade += mask*(abs(x)<hw)*stitch(y-hh+6,x)
    # Loose cotton at the waist, diagonal folds round the knees, and
    # the short accordion folds where the leg piles on top of the elastic.
    angle = col*pi/32
    sn, cs = np.sin(angle),np.cos(angle)
    sign = np.where(left,1,-1)
    def valley(d,width):
        return .38*np.exp(-((d/width-1.3)/1.25)**2)-np.exp(-(d/width)**2)
    shade += .115*valley(front-16-.067*(h-690),3.35)*np.exp(-((h-697)/41)**2)
    shade += .081*valley(front-36+.08*(h-680),3.9)*np.exp(-((h-693)/34)**2)
    shade += .061*valley(rear-24+.04*(h-680),4.5)*np.exp(-((h-643)/42)**2)
    shade += .059*valley(h-607+1.5*front+2*sign,8.5)*np.exp(-((front-12)/11)**2)
    shade += .063*valley(h-379+21*sn+sign*7,13)*np.exp(-((cs-.35)/.8)**2)
    shade += .057*valley(h-408-22*sn,12)*np.exp(-((cs+.5)/.75)**2)
    shade += .078*valley(sn+.34-.002*(h-241),.18)*np.exp(-((h-249)/108)**2)
    shade += .168*valley(h-158+13*sn*sn+6*sn*sign,6.2)*np.maximum(0,cs)
    shade += .115*valley(h-172-14*sn,7)*np.maximum(0,-cs)
    shade += (.081*np.sin(8*angle+.095*h+.8*sign)+.059*np.sin(12*angle-.13*h))*np.exp(-((h-139)/13)**2)
    shade -= .14*np.exp(-((h-128)/3.5)**2)
    shade += .063*np.cos(22*angle+.28*np.sin(.5*h+angle*6))*np.clip((130-h)/5,0,1)
    shade -= .16*np.exp(-((h-117.5)/.84)**2)
    shade -= .068*np.maximum(0,np.cos(20*angle+.09*h))*np.clip((130-h)/4,0,1)
    # Soft contact under the knot. In this UV chart the waistband occupies
    # a half-ring, so a column there spans about eight millimetres.
    shade -= .154*np.exp(-(front/9)**2-((h-731)/6)**2)
    shade -= .109*np.exp(-((front-9)/4)**2-((h-709)/20)**2)
    shade -= .075*np.exp(-((front-8)/3.1)**2-((h-687)/18)**2)
    textile(folder,'fleece',(184,191,217),shade)


def top_drape(angle, h, distance):
    """Broad bias folds into the front tuck, compression over the back hip."""
    s,c = sin(angle),cos(angle)
    x = s*80
    a = abs(x)
    free = ease(distance,1,18)
    wave = 1.35*sin(7*angle+.013*h)+.93*cos(11*angle+.021*h)
    folds = wave*bell(h-802,88)
    folds += 3.4*crease(a-46-.105*(h-791)-4*s,8)*bell(h-823,73)
    folds += 1.9*crease(a-62+.12*(h-887),5)*bell(h-891,42)
    if c>0:
        folds += 4.8*crease(x-18-.45*(h-752),11)*bell(h-776,44)
        folds += 3.9*crease(h-756+.52*x-4*sin(.09*x),7)*bell(x+40,33)
        folds += 2.9*crease(h-773-.42*x,6.5)*bell(x+48,24)
        folds += 3.8*crease(h-763+.74*x,7)*bell(x-59,28)
        folds -= 3.1*bell(x-5,14)*bell(distance-8,7)
    else:
        folds += 4.8*crease(h-715-.48*x-.002*x*x,8)*bell(x-24,46)
        folds += 3.8*crease(h-729+.40*x,7)*bell(x+40,25)
        folds += 2.8*crease(h-706-.09*x,6)*bell(x+4,54)
    folds += 2.2*sin(h*.21+2*s+3*c)*bell(h-722,33)*abs(s)**7
    return free*folds*ease(h,938,902)


def top(folder, block, hidden):
    mesh, rows = block
    # Keep the fitted shoulder block. Replace everything from just below
    # the armholes to the hem with a longer, independently weighted panel.
    first = rows[858]
    neck = rows[960]+97
    for name in ['cotton','binding','thread','armhole']:
        mesh.parts[name] = [f for f in mesh.parts[name] if min(f)>=first]
    for h,idx in rows.items():
        if h<858:
            continue
        for i in range(idx,idx+97):
            u = mesh.uv[i][0]
            mesh.uv[i] = (u,.025+(h-680)/410)
            # The neckline, upper chest and sleeve-cap weights are preserved.
            if h<=875:
                t = ease(h,815,890)
                mesh.weights[i] = {'Spine1':1-t,'Spine2':t}
    # Move the body UV seam from the centre chest to the back after sewing.
    # The original blocks for the arms and wrists are left in bind space.
    sleeves = {i for part in ['cotton','binding','thread','armhole']
               for f in mesh.parts[part] for i in f if i>=neck}
    for i in sleeves:
        u,v = mesh.uv[i]
        u = ((u*2048)%1024-16)/992
        t = (v*1024-736)*110/384
        x,y,z = mesh.points[i]
        sign = 1 if x>0 else -1
        r = (.56*(abs(x)-64)+.83*(y-925))
        extra = (10-5*r/36)*ease(t,24,82)
        ripple = 2.25*sin(2*pi*u*5+.022*t)*ease(t,15,54)
        mesh.points[i] = (x+sign*(.83*extra+.56*r*ripple/36),
                          y-.56*extra+.83*r*ripple/36,z+(z+17)*ripple/36)
        mesh.uv[i] = (u,.025+(305+t)/410)
    previous = None
    for d in [4,0,1,6,8,9,10,14,*range(20,178,6)]:
        ring = []
        for j in range(97):
            u = j/96
            a = u*2*pi
            s,c = sin(a),cos(a)
            front = max(0,c)
            hem = 680+59*front**3.4 + 1.4*sin(3*a+.25)+1.1*sin(7*a-1)
            hem += 4.6*bell(80*s-22,14)*front - 1.2*bell(80*s,14)*front
            y = hem+(858-hem)*d/178
            low = ease(y,812,679)
            rx = 78.2 + 29*low
            rz = 59+17.5*low
            centre = 2.2-11*low
            # A rolled return inside the hem and a soft pouch over the tie.
            lift = (4.5*bell(d-17,13)-8.5*bell(d,7))*front**5
            edge = (-3.1 if previous is None else -.65 if d==0 else .4 if d==1 else -.42 if d==9 else 0)
            x = (rx+edge)*s
            z = centre+(rz+edge+lift)*c
            hips, spine, chest = 1-ease(y,737,800), 1-ease(y,782,834), ease(y,815,890)
            weights = {'Hips':hips,'Spine':(1-hips)*spine,'Spine1':(1-hips)*(1-spine)-chest,'Spine2':chest}
            ring.append(((x,y,z),weights,(u,.025+d/410)))
        previous = mesh.row(ring,'cotton',previous)
    for j in range(96):
        a,b = previous+j,first+j
        mesh.parts['cotton'].extend([(a,a+1,b+1),(a,b+1,b)])
    finishes = ['cotton','binding','thread','armhole']
    obj = sewing.panel(mesh,finishes,'01  Relaxed cotton tee')
    sewing.sew_jersey(obj)
    # One atlas for jersey and bindings. Avoid a UV discontinuity through
    # the embroidery by wrapping the seam at the back per face corner.
    uv = obj.data.uv_layers.active.data
    for poly in obj.data.polygons:
        if max(uv[k].uv.y for k in poly.loop_indices) > .27:
            shift = .5 if sum(uv[k].uv.x for k in poly.loop_indices)/len(poly.loop_indices)<.5 else -.5
            for k in poly.loop_indices:
                uv[k].uv.x += shift
    obj.data.materials.clear()
    obj.data.materials.append(sewing.material('ivory'))
    obj.shape_key_add(name='Pattern')
    folds = obj.shape_key_add(name='Cotton drape')
    folds.value = 1
    for v in obj.data.vertices:
        x,z,y = v.co*1000
        if y>938 or abs(x)>111 or (y>844 and abs(x)>77):
            continue
        angle = atan2(x/84,(-z+3)/60)
        hem = 680+59*max(0,cos(angle))**3.4
        delta = top_drape(angle,y,y-hem)
        folds.data[v.index].co += Vector((sin(angle),-cos(angle),0))*(.001*delta)
    sewing.extract(mesh,finishes)
    sewing.panel(mesh,['skin'],'02  Neck and arms')
    # Export both shapes through the same subdivision and UV split. The
    # concealed end runs 28 mm down inside the elastic. Above the rim the
    # jersey rolls out again, leaving a softly gathered overhang. Release
    # the tuck gradually to the sides without moving the rear or side seams.
    sewing.export(obj,mesh)
    loose = np.asarray(mesh.points)*.001
    sewing.extract(mesh,['ivory'])
    tucked = obj.shape_key_add(name='Front tuck',from_mix=False)
    tucked.relative_key = folds
    tucked.value = 1
    visited = set()
    for loop in obj.data.loops:
        i = loop.vertex_index
        if i in visited:
            continue
        visited.add(i)
        u,v = uv[loop.index].uv
        d = (1-v-.025)*410
        a = (u-.5)*2*pi
        release = ease(abs(a-.026),.205,.61)
        amount = (1-release)*ease(d,69,35)
        q = folds.data[i].co.copy()
        # Lift the free corners on either side of the tuck. This is the
        # sloping fold that rolls down from the casing to the side seam.
        pinch_side = bell(abs(a-.018)-.59,.43)*ease(d,67,0)
        q.z += .011*pinch_side
        q.y -= .0025*pinch_side
        tucked.data[i].co = q
        if amount<=0:
            continue
        stations = [0,6,14,20,26,32,38,44,53,69]
        h = np.interp(d,stations,[719,727,738,745,749.5,748.7,752,758,770,785])
        depth = np.interp(d,stations,[47,47,48,50,53,60,67,70,69,65])
        pinch = ease(d,14,31)*ease(d,65,37)
        h += pinch*(2.0*sin(14*a-.6)+1.7*sin(5*a-.1))
        depth += pinch*(2.9*sin(19*a+.3)+1.6*cos(9*a))
        # Work in the pelvis frame. The band is about 55 mm deep at the
        # centre front. Keep the hidden rows behind both trouser styles.
        width = 69+14*ease(d,20,39)
        target = Vector((width*sin(a),5-depth*cos(a),h))*.001
        result = q.lerp(target,amount)
        # Roll out of the waistband on a continuous bias, avoiding a
        # rectangular notch where the exposed hem turns under the tie.
        fall = 680+69*max(0,cos(a))**2.45
        edge = 719+ease(abs(a-.026),.145,.345)*(fall-719)
        nominal = 680+59*max(0,cos(a))**3.4+11*bell(abs(a-.018)-.59,.43)
        result.z += .001*(edge-(719+(nominal-719)*release))*ease(d,43,0)
        tucked.data[i].co = result
    sewing.export(obj,mesh)
    assert loose.shape == (len(mesh.points),3)
    mesh.save('lounge-tee', hidden)
    # The two tops share the arm/waist insert and exactly the same school
    # waistband. Reindex its squat key around the new cotton panel.
    key = plistlib.loads((folder/'school-bend.bin').read_bytes())
    skirt = plistlib.loads((folder/'school-waist.mesh').read_bytes())
    start = key['teeCount']-len(skirt['vertices'])//32
    old = np.frombuffer(key['tee'],'<f4').reshape(-1,4)
    old_band = old[old[:,0]>=start].copy()
    old_band[:,0] += len(mesh.points)-start
    shirt_start = min(min(tri) for tri in mesh.parts['ivory'])
    lining = old[old[:,0]<shirt_start]
    # The pleated skirt sits 33 mm lower than the joggers. Release the
    # front tuck and clear the outer pleat roots at the back.
    pts = loose
    xy = np.asarray(mesh.uv)
    cloth = np.arange(len(pts))>=shirt_start
    edge = np.flatnonzero(cloth & (xy[:,1]<.29))
    theta = 2*pi*(xy[edge,0]-.5)
    reach = np.clip((.29-xy[edge,1])/.25,0,1)
    reach *= reach*(3-2*reach)
    cs = np.cos(theta)
    pts[edge,1] += reach*(.019-.057*np.maximum(0,cs)**3.4)
    pts[edge,2] += reach*(.010*cs-.002)
    pts[edge,0] -= reach*.003*np.sin(theta)
    rest = np.column_stack((edge,pts[edge])).astype('<f4')
    (folder/'lounge-skirt.bin').write_bytes(rest.tobytes())
    x,y,z = pts.T
    ids = np.flatnonzero((np.arange(len(pts))>=shirt_start)&(y<.822))
    t = np.clip((.822-y[ids])/.106,0,1)
    rise = (.035+.205*(z[ids]+.010))*t*t*(3-2*t)
    moved = pts[ids]+np.column_stack((rise*0,rise,.085*rise))
    moved[:,2] -= np.clip(-z[ids]/.064,0,1)*.010*t*t
    rows = np.vstack((lining,np.column_stack((ids,moved)),old_band)).astype('<f4')
    (folder/'lounge-bend.bin').write_bytes(rows.tobytes())
    return obj


def cord(mesh, controls, radius, material='drawcord', closed=False):
    """Catmull-Rom centreline with a round cross-section and rolled ends."""
    p = np.asarray(controls,float)
    if closed:
        p = np.vstack([p[-1],p,p[:2]])
    else:
        p = np.vstack([p[0],p,p[-1]])
    previous = None
    for i in range(len(p)-3):
        a,b,c,d = p[i:i+4]
        C = 2*a-5*b+4*c-d
        D = 3*(b-c)+d-a
        for j in range(5 if i==len(p)-4 else 4):
            t = j/4
            q = b+.5*t*(c-a+t*(C+t*D))
            along = Vector(c-a+t*(2*C+3*t*D)).normalized()
            side = Vector((0,0,1)).cross(along).normalized()
            up = along.cross(side)
            r = radius
            if not closed:
                r *= min(1,.12+4*(i+t),.12+4*(len(p)-3-i-t))
            ring = []
            for k in range(11):
                angle = k*pi/5
                pos = q+r*np.array(side*cos(angle)+up*sin(angle))
                ring.append((pos,{'Hips':1},(k/10,(i+t)/(len(p)-3))))
            previous = mesh.row(ring,material,previous)


def drawstring(mesh):
    for sign in [-1,1]:
        eyelet = [(sign*9+2.35*cos(a),731+2.35*sin(a),55.2-.5*sin(a))
                  for a in np.arange(12)*pi/6]
        cord(mesh,eyelet,.67,'cordEye',True)
        # Cross the tails behind the loops. The right tail ends a little higher.
        end = 675-3.4*sign
        cord(mesh,[(9*sign,731,52),(8*sign,731,57),(3*sign,730,61),
                   (9*sign,716,65),(12*sign,699,66),(14*sign,end,66)],1.45)
        cord(mesh,[(sign*1.5,730,61),(sign*10,725,63),(sign*17,713,66.5),
                   (sign*19,702+sign,68),(sign*15,701+sign,68.5),
                   (sign*11,716,68),(sign*4,728,65),(0,730,62)],1.36)
        cord(mesh,[(sign*14,end+2.4,66),(sign*14,end,66),(sign*14,end-2.1,66)],2.23,'tip')
    for x in [-1.4,1.4]:
        cord(mesh,[(x-2.1,733,60),(x-1.5,733,63),(x+1,730,65),(x+1.7,726,63),
                   (x+.7,727,60)],1.6)


def leg_point(p, uv):
    """Ease out the lower leg and gather the extra fabric into elastic."""
    x,y,z = p
    u,v = uv
    h = round(750-635*v,2)
    side = 1 if u>=.5 else -1
    a = ((u*1024)%512-.5)/511*2*pi
    s,c = sin(a),cos(a)
    if h<550:
        # Lower cuff return, elastic rib, gathering seam, then the bloused leg.
        height = [115,116,118,124,125,127,133,142,151,160,169,178,187,232,322,394,475,550]
        radius = [25.1,27.9,28.1,28,27.6,28.7,35,43,47.4,48,47.7,47,46,45.8,45,46.5,49,49]
        rx = np.interp(h,height,radius)
        rz = rx+np.interp(h,[115,127,151,277,394,550],[1,1.4,3,4,3,0])
        yy = np.interp(h,height,[106,105,107,119,121,122,126,134,141,149,156,164,176,232,322,394,475,550])
        cx = np.interp(h,[105,232,322,394,520,550],[61,59,57,53.5,51,50])
        cz = np.interp(h,[105,232,322,394,520,550],[-30,-30,-24,-15,-8,-8])
        # Shallow oblique tension at the knee, long loose folds in the shin,
        # deep, asymmetric compression above the ankle.
        drape = 1.1*sin(4*a+.012*h+side)+.66*cos(7*a-.019*h+.8)
        drape += 2.1*crease(h-379+21*s+side*7,14)*bell(c-.35,.8)
        drape += 1.45*crease(h-408-22*s,13)*bell(c+.5,.75)
        drape += 1.9*crease(s+.34-.002*(h-241),.19)*bell(h-249,98)
        drape += 7.5*crease(h-158+13*s*s+6*s*side,8)*max(0,c)
        drape += 3.5*crease(h-172-14*s,9)*max(0,-c)
        drape += 5.5*sin(8*a+.095*h+.8*side)*bell(h-141,19)
        drape += 2.3*sin(12*a-.13*h)*bell(h-135,14)
        cuff = ease(h,133,125)
        drape = drape*(1-cuff)+cuff*(1.14*cos(20*a+.09*h)+.39*sin(13*a))
        yy += (1-cuff)*bell(h-160,32)*(2*sin(5*a)+2.8*sin(2*a+.35))
        blend = ease(h,487,550)
        cut = np.array([side*(cx+rx*s),yy,cz+rz*c])
        delta = np.array([side*s*drape,0,c*drape])
        return cut*(1-blend)+np.array(p)*blend, delta*(1-blend)
    # Widen the thigh on the outside only, so neither inseam crosses centre.
    # Around the shared rise both panels converge to exactly the same point.
    full = ease(h,550,612)
    width = full*(2.1+.8*bell(h-654,36))
    cut = np.array([x*(1+width/102),y+4.6*ease(h,706,745),
                    z+full*c*(3.7+4.8*max(0,-c)*bell(h-656,49))])
    arc = a*51
    d = 1.55*sin(a*8+side*.4+.012*h)*bell(h-694,42)
    d += 2.5*crease(arc-16-.067*(h-690),6)*bell(h-690,42)
    d += 2.2*crease(arc-36+.08*(h-680),5)*bell(h-694,32)
    d += 1.75*crease(arc-136-.04*(h-680),6)*bell(h-643,48)
    d += 3.2*crease(h-604+.85*abs(x),9)*bell(abs(x)-28,27)*max(0,c)
    d += .95*sin(25*a+.13*h)*bell(h-736,16)
    d += .66*bell(h-727,2)-.4*bell(h-730,1)
    d *= ease(h,550,580)*ease(abs(x),0,16)
    return cut, np.array([side*s*d,0,c*d])


def joggers(folder, mesh, hidden):
    sewing.refine_jeans(mesh)
    mesh.parts['fleece'] = mesh.parts.pop('denim')
    # Bake the pose solver's rise and seat support in this mesh's index space.
    tie_start = len(mesh.points)
    drawstring(mesh)
    ids = []
    pos = np.asarray(mesh.points,float)
    base = pos.copy()
    delta = np.zeros_like(pos)
    for i in {v for f in mesh.parts['fleece'] for v in f}:
        base[i],delta[i] = leg_point(pos[i],mesh.uv[i])
    mesh.points = list(base)
    obj = sewing.panel(mesh,['fleece'],'03  Drawstring joggers',order=ids)
    # Reuse the common leg block's inverse-skinned chair pose. Fade the extra
    # fullness where the ankle crosses the knee, retain the ribbed cuffs.
    chair = np.fromfile(folder/'jeans-seat.bin','<f4').reshape(-1,6)[:tie_start,:3]*1000
    assert len(chair)==tie_start and np.isfinite(chair).all()
    seated = base+delta
    seated[:tie_start] += chair-pos[:tie_start]
    for i in ids:
        h = 750-635*mesh.uv[i][1]
        influence = 1-.86*ease(h,163,264)*ease(h,702,590)
        seated[i] = chair[i]+(base[i]-pos[i]+delta[i])*influence
    # Rest the cord ends on the lap instead of letting them enter the thigh.
    def lap(points):
        x,y,z = points.T
        drop = np.maximum(0,731-y)
        return np.column_stack([x,y+19+.77*drop,z+.89*drop])
    seated[tie_start:] = lap(base[tie_start:])
    def shape(obj,name,coords):
        key = obj.shape_key_add(name=name,from_mix=False)
        data = coords[:,[0,2,1]]*[.001,-.001,.001]
        key.data.foreach_set('co',np.ascontiguousarray(data,dtype='<f4').ravel())
        return key
    folds = shape(obj,'Elastic and folds',(base+delta)[ids])
    folds.value = 1
    sitting = shape(obj,'Seated',seated[ids])
    sitting.relative_key = folds
    sewing.panel(mesh,['skin'],'04  Ankles')
    for finish, title in [('drawcord','05  Bow and tails'),('cordEye','06  Eyelets'),('tip','07  Knotted tips')]:
        keys = []
        detail = sewing.panel(mesh,[finish],title,order=keys)
        detail.shape_key_add(name='Basis')
        shape(detail,'Seated',seated[keys])
    # Preserve panel order across UV seams for the runtime knee solver.
    bpy.context.view_layer.update()
    evaluated = obj.evaluated_get(bpy.context.evaluated_depsgraph_get()).data
    coords = np.empty((len(ids),3),'<f4')
    evaluated.vertices.foreach_get('co',coords.ravel())
    rest = base.copy()
    rest[ids] = coords[:,[0,2,1]]*[1000,1000,-1000]
    assert np.max(abs(rest-base-delta)) < .001
    assert rest[ids,1].min() < 107 and abs(rest[ids,0][rest[ids,1]<118]).max() < 93
    mesh.points = list(rest)
    mesh.save('joggers',hidden)
    # The game welds these UV splits after skinning. Do the same in the
    # editor after shape evaluation, keeping both pattern charts editable.
    weld = obj.modifiers.new('Sewn panel edges','WELD')
    weld.merge_threshold = .000003
    (folder/'joggers-seat.bin').write_bytes(mesh.vertices(seated)[:,:6].tobytes())
    (folder/'joggers-pelvis.bin').write_bytes(mesh.support.tobytes())
    (folder/'joggers-rise.bin').write_bytes(mesh.rise_follow.tobytes())


def bake(folder, project, tee, pants, upper, lower):
    sewing.colors.update(drawcord=(183,191,213),cordEye=(107,120,149),tip=(199,200,214))
    cotton_map(folder)
    fleece_map(folder)
    shirt = top(folder,tee,upper)
    joggers(folder,pants,lower)
    studio()
    sewing.save(project,shirt.name,height=.535,distance=1.26)



def studio():
    """Keep the skin inserts for fitting, but show only the clothes on open."""
    scene = bpy.context.scene
    for name in ['02  Neck and arms','04  Ankles']:
        obj = bpy.data.objects[name]
        obj.hide_set(True)
        obj.hide_render = True
    centre = Vector((0,0,.535))
    stage = bpy.data.collections.new('Studio')
    scene.collection.children.link(stage)
    def aim(data,position):
        obj = bpy.data.objects.new(data.name,data)
        stage.objects.link(obj)
        obj.location = position
        obj.rotation_euler = (centre-obj.location).to_track_quat('-Z','Y').to_euler()
        obj.hide_set(True)
        return obj
    for name,angle in [('Front',0),('Back',pi),('Left',pi/2),('Right',-pi/2)]:
        lens = bpy.data.cameras.new(name)
        lens.type = 'ORTHO'
        lens.ortho_scale = .975
        camera = aim(lens,(2*sin(angle),-2*cos(angle),.535))
        if name=='Front':
            scene.camera = camera
    for name,power,position,size in [('Softbox',38,(-.75,-.85,1.45),.72),
                                     ('Bounce',15,(.92,-.8,.84),.88),
                                     ('Rim',30,(.46,.85,1.21),.68)]:
        light = bpy.data.lights.new(name,'AREA')
        light.energy = power
        light.shape = 'DISK'
        light.size = size
        aim(light,position)
    scene.render.engine = 'CYCLES'
    scene.cycles.samples = 24
    scene.cycles.use_denoising = True
    scene.render.resolution_x = 840
    scene.render.resolution_y = 1560
    scene.render.resolution_percentage = 100
    scene.render.filepath = '//Lounge.png'
    scene.render.film_transparent = True
    scene.view_settings.view_transform = 'AgX'
    for screen in bpy.data.screens:
        for area in screen.areas:
            if area.type=='VIEW_3D':
                space = area.spaces.active
                space.overlay.show_overlays = False
                space.region_3d.view_perspective = 'ORTHO'
