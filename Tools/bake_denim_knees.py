"""Bake smooth rotations where crossed knee/shin axes would collapse the denim.
Usage: python3 Tools/bake_denim_knees.py Build/ShiomiOtoha.app/Contents/Resources/pet.json Build/denim-refine/all-before/axes Resources/Clothing/knees.bin
Input matrices are root-relative skinning matrices at 30 Hz, before garment corrections.
"""
from collections import defaultdict
from pathlib import Path
import json, plistlib, sys
import numpy as np


def dot(a,b):
    return np.sum(a*b,axis=-1,keepdims=True)


def unit(v):
    return v/np.maximum(1e-8,np.linalg.norm(v,axis=-1,keepdims=True))


def closest(x,y):
    # Closest points on the two finite bone segments.
    a,b=x[:,1]-x[:,0],y[:,1]-y[:,0]
    d=x[:,0]-y[:,0]
    A,B,C,D,E=dot(a,a),dot(a,b),dot(b,b),dot(a,d),dot(b,d)
    s=np.clip((B*E-C*D)/np.maximum(A*C-B*B,1e-6),0,1)
    t=np.clip((B*s+E)/C,0,1)
    s=np.clip((B*t-D)/A,0,1)
    return s,t,d+a*s-b*t


def smooth(x):
    p=np.pad(x,[(2,2)]+[(0,0)]*(x.ndim-1),mode='edge')
    return (p[:-4]+4*p[1:-3]+6*p[2:-2]+4*p[3:-1]+p[4:])/16


def rotate(a,b):
    a,b=unit(a),unit(b)
    return unit(np.concatenate([np.cross(a,b),1+dot(a,b)],axis=-1))


def solve(original):
    # Resolve overlapping capsules, preserving segment lengths and the
    # world rotation of both shoes. Work on the whole clip to avoid
    # changing the separation direction on either side of a crossing.
    size=np.linalg.norm(np.diff(original,axis=2),axis=-1,keepdims=True)
    pts=original.copy()
    guide={}
    for i,j in ((0,1),(1,0)):
        _,_,d=closest(original[:,0,i:i+2],original[:,1,j:j+2])
        # When a shin briefly passes all the way through the opposite
        # thigh, the unsigned nearest normal points to the wrong side.
        # Use the approach and exit to orient that short interval.
        before=np.vstack([d[:1].repeat(2,axis=0),d[:-2]])
        after=np.vstack([d[2:],d[-1:].repeat(2,axis=0)])
        axis=unit(before+after)
        reverse=(dot(unit(before),unit(after))>.62)&(dot(unit(d),axis)<-.78)
        guide[i,j]=np.where(reverse,axis,0.)
    for step in range(9):
        corr=np.zeros_like(pts)
        for i,j in [(0,0),(0,1),(1,0),(1,1)]:
            s,t,d=closest(pts[:,0,i:i+2],pts[:,1,j:j+2])
            distance=np.linalg.norm(d,axis=1,keepdims=True)
            if (i,j) in guide:
                orient=guide[i,j]
                flipped=dot(d,orient)<0
                d=np.where(flipped,-d,d)
                distance=np.where(flipped,-distance,distance)
            need=np.maximum(0,(83 if i==j==0 else 76)-distance)
            if not need.any():
                continue
            n=unit(np.where(distance<13,smooth(smooth(d)),d))
            u,v=s+i,t+j
            # Knees take up a crossing first, the ankle moves only
            # when the contact is further down the calf.
            ku,kv=1-abs(1-u),1-abs(1-v)
            au,av=np.maximum(0,u-1),np.maximum(0,v-1)
            push=need*n/np.maximum(0.30,ku*ku+kv*kv+au*au+av*av)
            for side,k,a,sign in [(0,ku,au,1),(1,kv,av,-1)]:
                off=np.stack([k*push,a*push],axis=1)*sign
                prev=corr[:,side,1:]
                prev[:]=np.where(dot(prev,prev)<dot(off,off),off,prev)
        if not corr.any() and not step:
            return None
        pts+=smooth(corr)*0.68
        pts=original+smooth(pts-original)*0.30+(pts-original)*0.70
        for i in (0,1):
            pts[:,:,i+1]=pts[:,:,i]+unit(pts[:,:,i+1]-pts[:,:,i])*size[:,:,i]
    return rotate(np.diff(original,axis=2),np.diff(pts,axis=2))


def bake(rig,folder,destination):
    bones=json.loads(rig.read_text())['bones']
    names={j['name'].split(':')[-1]:i for i,j in enumerate(bones)}
    ids=[names[side+part] for side in ('Left','Right') for part in ('UpLeg','Leg','Foot')]
    order=ids+[names['Hips']]
    bind=np.linalg.inv(np.array([bones[i]['inverse'] for i in order]).reshape(-1,4,4).transpose(0,2,1))
    clips=defaultdict(list)
    for path in folder.glob('*.bin'):
        name,frame=path.stem.rsplit('#',1)
        clips[name].append((int(frame),path))
    result={}
    for name,paths in sorted(clips.items()):
        if name in ('SideSit','Air_Squat'):
            continue
        assert sorted(i for i,_ in paths)==list(range(len(paths)))
        mats=np.stack([np.fromfile(p,'<f4').reshape(-1,4,4)[order].transpose(0,2,1) for i,p in sorted(paths)])@bind
        pose=mats[:,:6,:3,3].reshape(-1,2,3,3)*1000
        change=solve(pose)
        if change is None:
            continue
        a=np.zeros((len(pose),2,4,4))
        a[:,:,:,3]=1
        a[:,:,1:3]=change
        # Inverse parent correction times child correction, then convert
        # its rotation axis back from model space to the parent's basis.
        v,w=a[...,:3],a[...,3:]
        q=w[:,:,:-1]*v[:,:,1:]-w[:,:,1:]*v[:,:,:-1]-np.cross(v[:,:,:-1],v[:,:,1:])
        parent=mats[:,[6,0,1,6,3,4],:3,:3]
        local=np.einsum('nijc,nij->nic',unit(parent.transpose(0,1,3,2)).transpose(0,1,3,2),q.reshape(-1,6,3))
        values=np.rint(local*32767).astype('<i2')
        if values.any():
            result[name]=values.tobytes()
    destination.write_bytes(plistlib.dumps(result,fmt=plistlib.FMT_BINARY))
    print(len(result),'clips adjusted')


if __name__=='__main__':
    bake(*map(Path,sys.argv[1:]))
