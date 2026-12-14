"""Fit the denim outfit's shoes to the motion library, in millimetres.

Run after knee fitting and ankle limits, before fitting the shoes. Example:
  python3 Tools/bake_denim_feet.py Build/denim-refine/knee-pass/axes Resources/Clothing/feet.bin
The sampler writes a column-major skinning palette per frame, named action#frame.bin.
No references to desktop assets are stored in the app.
"""
import argparse
from pathlib import Path
import json
import plistlib
import numpy as np


def norm(x):
    return np.sqrt(np.sum(x*x, axis=-1))


def normalize(x):
    return x / np.maximum(1e-9, norm(x))[..., None]


def transpose(m):
    return m.swapaxes(-1, -2)


def rotation(a, b):
    """Shortest arc carrying the old bone direction onto the new one."""
    a, b = normalize(a), normalize(b)
    x, y, z = np.moveaxis(np.cross(a, b), -1, 0)
    zero = 0*x
    m = np.stack([zero,-z,y,z,zero,-x,-y,x,zero], -1).reshape(a.shape+(3,))
    return np.eye(3) + m + (m @ m)/(1+(a*b).sum(-1))[..., None, None]


def packed(rot, parent):
    # Local left multiplication by the relative world-space rotation change.
    prior = np.broadcast_to(np.eye(3), rot.shape).copy()
    prior[:,:,1:] = rot[:,:,:-1]
    q = transpose(parent) @ transpose(prior) @ rot @ parent
    s = np.sqrt(1+np.trace(q, axis1=-1, axis2=-2))*2
    vec = (q-transpose(q))[...,[2,0,1],[1,2,0]] / s[...,None]
    assert np.isfinite(vec).all() and norm(vec).max() < 0.5
    return np.rint(vec*32767).astype('<i2')


def probes(joint, shoe):
    # Swept profiles measured on the Mary Jane heel, sole, vamp, bare
    # ankle, cuff, calf, and lower thigh. Omit the inside of the shoe.
    foot = np.array([[-39,38,42],[-14,38,45],[15,35,45],[43,32,46],
                     [68,31,46],[84,29,38],[-36,69,34],[-5,68,35],
                     [-53,21,37],[-27,20,42],[0,20,44],[30,22,46],
                     [57,22,47],[82,23,43]])
    n = len(foot)
    levels = np.array([23,52,82,115,150,185,220,255,290,325,360,395,430,465,500,535])
    radii = [28,41,43,42,43,44,46,46,45,45,47,48,50,53,56,59]
    hip, knee, ankle = joint.transpose(2,0,1,3)
    x = (61+0.065*(foot[:,0]+28))[None,:]*np.array([[1],[-1]])
    p = np.stack(np.broadcast_arrays(x,foot[:,1],foot[:,0],np.ones(n)*1000),-1)
    shoes = p @ transpose(shoe[:,:,:3,:])
    lower = np.clip(1-levels/330,0,1)
    upper = np.clip((levels-330)/305,0,1)
    tubes = ankle[:,:,None]*lower[:,None]+knee[:,:,None]*(1-lower-upper)[:,None]+hip[:,:,None]*upper[:,None]
    # The calf correction tapers towards the knee. The short residual shift
    # at the knee comes from the much smaller thigh rotation.
    influence = np.r_[np.ones(n),0.84*lower+0.16*(1-upper)]
    r = np.r_[foot[:,2],radii]
    i,j = np.where((np.arange(len(r))[:,None]<n+1)|(np.arange(len(r))<n+1))
    # The exposed ankle lies inside its own cuff, but must remain
    # clear of the opposite trouser leg through a crossing.
    ii,jj=np.where((np.arange(len(r))[:,None]>=n+1)&(np.arange(len(r))[:,None]<n+3)&(np.arange(len(r))>=n+1))
    gap=np.r_[r[i]+r[j],r[jj]+24,r[jj]+24]
    return np.concatenate((shoes,tubes),axis=2), influence, np.r_[i,ii,jj], np.r_[j,jj,ii],gap


def best_path(delta, dirs, left, right, weight, indices, radius, axis):
    """Choose a common route around contact over time, not a new side at every key."""
    i,j = indices
    count = len(delta)
    choices = np.zeros((count,len(dirs),3))
    # A small set of rays bounds the search. Solve the exit of each ray
    # from the forbidden region of a sphere pair by the quadratic formula.
    a,b = np.nonzero(norm(delta)<radius+8)
    if not len(a): return np.zeros((count,3))
    speed = left[a]*weight[i[b],None,None] + right[a]*weight[j[b],None,None]
    motion = speed @ dirs.T
    length = np.maximum((motion**2).sum(axis=1),1e-5)
    dot = (delta[a,b,:,None]*motion).sum(axis=1)
    dist = (delta[a,b]**2).sum(axis=1)-radius[b]**2
    root = dot**2-length*dist[:,None]
    step = np.where(root>0,(np.sqrt(np.maximum(root,0))-dot)/length,0)
    x = np.zeros((count,len(dirs)))
    np.maximum.at(x,a,np.clip(step,0,250))
    choices[:]=x[:,:,None]*dirs
    # Ground-supported steps favour lateral movement. The temporal term
    # keeps a turning foot on one side of its partner throughout a pass.
    cost = x**2*(1+0.3*dirs[None,:,1]**2+0.14*(1-np.einsum('ij,kj->ik',axis,dirs)))
    path = np.zeros_like(cost,dtype=int)
    active = np.flatnonzero(x.max(1)>0)
    if not len(active): return np.zeros((count,3))
    distance = (dirs @ dirs.T)*2
    for t in active:
        if not t or not x[t-1].any():continue
        jump = x[t-1,:,None]**2+x[t,None,:]**2-distance*x[t-1,:,None]*x[t,None,:]
        m = cost[t-1,:,None]+5*jump
        path[t] = np.argmin(m,axis=0)
        cost[t] += np.min(m,axis=0)
    k = np.argmin(cost,axis=1)
    for t in active[::-1]:
        if t and x[t-1].any(): k[t-1]=path[t,k[t]]
    return choices[np.arange(count),k]


def fit(joint,shoe,loop):
    hip,knee,ankle = joint.transpose(2,0,1,3)
    lower = ankle-knee
    upper = knee-hip
    eye = np.eye(3)
    def project(v):
        unit=normalize(v)
        return eye - unit[...,None]*unit[...,None,:]
    # Keep a planted foot steadier when the other one is in flight.
    share = 0.5+np.clip((ankle[:,0,1]-ankle[:,1,1])/420,-0.15,0.15)
    share = np.stack((share,1-share),axis=1)[...,None,None]
    shins = 0.84*share*project(lower)
    thighs = 0.16*share*project(upper)
    move = shins + thighs
    axis = normalize(hip[:,0]-hip[:,1])
    centers,weight,i,j,radius = probes(joint, shoe)
    sep = centers[:,0,i]-centers[:,1,j]
    phase = np.arange(24)*(np.pi/12)
    rays = np.stack((np.cos(phase),np.zeros_like(phase),np.sin(phase)),axis=-1)
    rays = np.concatenate([rays,normalize(rays[::2]+[0,.72,0]),normalize(rays[::2]-[0,.72,0]),np.array([[0,1,0],[0,-1,0]])])
    q = best_path(sep,rays,move[:,0],move[:,1],weight,(i,j),radius,axis)
    if not np.any(q): return None
    end = len(q)-1
    def at(offset):
        t = np.arange(len(q))+offset
        return t%end if loop else np.clip(t,0,end)
    # Spread an avoidance gesture over neighbouring keys. Never blur the
    # original pose or the timing of the clip itself.
    offsets=np.arange(-5,6)
    kernel=np.exp(-0.5*(offsets/2.05)**2)
    window = np.array([at(k) for k in offsets])
    def smooth(v):
        return np.einsum('i,ijk->jk',kernel/kernel.sum(),v[window])
    def rotations(v):
        p = v[:,None,:,None]*np.array([1,-1])[None,:,None,None]
        a = normalize(upper+(thighs@p)[...,0])*norm(upper)[...,None]
        b = normalize(lower+(shins@p)[...,0])*norm(lower)[...,None]
        ka = a-upper
        fa = ka+b-lower
        delta = ka[:,:,None,:]*(1-weight[:,None])/0.84 + fa[:,:,None,:]*np.maximum(0,weight[:,None]-.16)/0.84
        return sep+delta[:,0,i]-delta[:,1,j],a,b
    v = smooth(q)*1.10
    # Project residual overlaps along their true local contact normals.
    # Iterate with a shrinking low-pass window so a glancing contact does
    # not cause a one-frame jump in the ankle.
    for step in range(16):
        d,_,_=rotations(v)
        error = radius-norm(d)
        active = np.nonzero(error.max(1)>0.08)[0]
        if not len(active):break
        k = error[active].argmax(1)
        direction = normalize(d[active,k])
        J = move[active,0]*weight[i[k],None,None]+move[active,1]*weight[j[k],None,None]
        gradient = (J@direction[...,None])[...,0]
        correction = gradient*(error[active,k]+0.75)[:,None]/np.maximum(0.09,(gradient*gradient).sum(1))[:,None]
        corr = np.zeros_like(v)
        corr[active] = correction * np.minimum(1,24/np.maximum(1,norm(correction)))[:,None]
        v += corr*0.28 + smooth(corr)*1.04
        v *= np.minimum(1,155/np.maximum(1,norm(v)))[:,None]
        if loop:v[-1]=v[0]
    _,a,b=rotations(v)
    r = np.broadcast_to(eye,(len(v),2,3,3,3)).copy()
    r[:,:,0]=rotation(upper,a)
    r[:,:,1]=rotation(lower,b)
    return r


def clear_heel(name, joint, rotations):
    # In the deeply tucked floor poses the tall back of the heel reaches
    # the waistband. These frame-centred clearances were measured against
    # the fitted seat, which is not represented by the two lower-leg tubes.
    # Unfold the knee a little and counterrotate the shoe. Neither the hip
    # nor the knee centre needs to move to keep the heel off the waistband.
    clearances = {
        'Breakdance_Footwork_1': [(45,0,6)],
        'Breakdance_Ending_3': [(109,0,11)],
        'Breakdance_Footwork_To_Idle_2': [(102,1,14),(205,0,8)],
    }
    if name not in clearances:
        return rotations
    if rotations is None:
        rotations = np.broadcast_to(np.eye(3),(len(joint),2,3,3,3)).copy()
    for key,side,distance in clearances[name]:
        phase = np.clip((np.arange(len(joint))-key)/5,-1,1)
        ease = (1+np.cos(np.pi*phase)) * 0.5
        hip,knee,foot = joint[:,side].transpose(1,0,2)
        thigh = (rotations[:,side,0]@(knee-hip)[...,None])[...,0]
        shin = (rotations[:,side,1]@(foot-knee)[...,None])[...,0]
        offset = normalize(thigh+shin)*(ease*distance)[:,None]
        rotations[:,side,1] = rotation(foot-knee,shin+offset)
    return rotations


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('axes', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--rig', default='Build/ShiomiOtoha.app/Contents/Resources/pet.json',type=Path)
    parser.add_argument('--only',nargs='*')
    args=parser.parse_args()
    bones=json.loads(args.rig.read_text())['bones']
    ids={b['name'].split(':')[-1]:i for i,b in enumerate(bones)}
    legs=np.array([[ids[s+t] for t in ('UpLeg','Leg','Foot')] for s in ('Left','Right')])
    parents=np.array([[bones[i]['parent'] for i in row] for row in legs])
    bind=np.array([b['inverse'] for b in bones]).reshape(-1,4,4).transpose(0,2,1)
    rest=np.linalg.inv(bind)
    groups={}
    for file in args.axes.glob('*.bin'):
        name,frame=file.stem.rsplit('#',1)
        groups.setdefault(name,{})[int(frame)]=file
    assert groups
    result={}
    for name,files in sorted(groups.items()):
        if args.only and name not in args.only:continue
        matrices=np.stack([np.fromfile(files[i],'<f4').reshape(-1,4,4).transpose(0,2,1) for i in range(len(files))])
        world=matrices @ rest
        joint=world[:,:,:3,3][:,legs]*1000
        parent=world[:,parents,:3,:3]
        parent=transpose(normalize(transpose(parent)))
        loop=len(files)>1 and np.max(norm(joint[0]-joint[-1]))<0.1
        rot=fit(joint,matrices[:,legs[:,2]],loop)
        rot=clear_heel(name,joint,rot)
        if rot is not None:
            data=packed(rot,parent)
            result[name]=data.tobytes()
    print(len(result),'adjusted clips,',sum(len(x) for x in result.values())//36,'keys')
    args.output.write_bytes(plistlib.dumps(result,fmt=plistlib.FMT_BINARY))


if __name__=='__main__':
    main()
