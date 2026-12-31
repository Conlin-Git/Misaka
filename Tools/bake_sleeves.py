"""Shape the sleeves of the short tee for every arm pose.

    Tests/run.sh --arm-poses <folder>
    python Tools/bake_sleeves.py <folder> cut.mesh Resources/Clothing

Runs in Blender 4.5 Python (NumPy only). cut.mesh is the tee as tailor.py sews it, with the
arms held out. A rigid tube on the arm would turn into the ribs as soon as the arm hangs. Here
each sleeve is a smooth surface from the armhole to a cuff around the arm. It lies against the
arm and the side of the shirt while the arm hangs and opens as the arm goes up, and the shirt
gives way where the arm presses on it. Writes tee.mesh, whose rest shape is the standing pose, and
tee-sleeves.bin with the change towards other poses. Lengths are mm in the bind frame of Spine2.
"""
import json
from pathlib import Path
import plistlib
import struct
import sys

import numpy as np

from finish_clothing import sleeve_folds

CLOTH=('cotton','binding','thread','armhole','fray')
BONES=['LeftShoulder','LeftArm','RightShoulder','RightArm']
def ease(a,b,x): t=np.clip((x-a)/(b-a),0,1); return t*t*(3-2*t)
class Tee:
    def __init__(s,path):
        d=plistlib.load(open(path,'rb')); s.d=d; s.v=np.frombuffer(d['vertices'],'<f4').reshape(-1,8).astype(float); s.X=s.v[:,:3]*1000
        J=np.frombuffer(d['joints'],'<u2').reshape(-1,4); w=np.frombuffer(d['weights'],'<f4').reshape(-1,4); n=len(s.X)
        name=[b.split(':')[-1] for b in d['bones']]; alias={'TeeSleeve_L':'LeftArm','TeeSleeve_R':'RightArm'}
        s.w=np.zeros((n,4))
        for k in range(4):
            for b,bn in enumerate(name):
                t=alias.get(bn,bn)
                if t in BONES: m=J[:,k]==b; s.w[m,BONES.index(t)]+=w[m,k]
        s.part={p['finish']:np.frombuffer(p['indices'],'<u4').reshape(-1,3).astype(int) for p in d['parts']}
        tri=np.concatenate([s.part[c] for c in CLOTH]); s.ids=np.unique(tri)
        key=np.round(s.X[s.ids],3); _,first,inv=np.unique(key,axis=0,return_index=True,return_inverse=True); inv=inv.ravel()
        s.rep=s.ids[first]; s.to=np.full(n,-1); s.to[s.ids]=inv; s.tri=s.to[tri]; s.tri=s.tri[(s.tri[:,0]!=s.tri[:,1])&(s.tri[:,1]!=s.tri[:,2])&(s.tri[:,0]!=s.tri[:,2])]
        s.P=s.X[s.rep]; s.W=s.w[s.rep]; m=len(s.P)
        # the row at the seam: vertices shared by the body chart and a sleeve chart
        sl=np.zeros(n,bool); sl[s.ids]=s.v[s.ids,7]>.69; sl[np.unique(s.part['fray'])]=True
        a=np.zeros(m,bool); b=np.zeros(m,bool); a[s.to[s.ids[sl[s.ids]]]]=True; b[s.to[s.ids[~sl[s.ids]]]]=True; seam=a&b
        s.group=np.where(a&~seam,np.where(s.P[:,0]>0,1,2),0); e=np.concatenate([s.tri[:,[0,1]],s.tri[:,[1,2]],s.tri[:,[2,0]]]); s.e=np.unique(np.sort(e,1),axis=0)
        s.ring=np.full(m,99); s.ring[seam]=0
        for r in range(1,40):
            f=s.ring==r-1; h=np.zeros(m,bool); h[s.e[f[s.e[:,0]],1]]=True; h[s.e[f[s.e[:,1]],0]]=True; s.ring[h&(s.ring==99)]=r
    def normals(s,P):
        n=np.zeros_like(P); a,b,c=P[s.tri[:,0]],P[s.tri[:,1]],P[s.tri[:,2]]; q=np.cross(b-a,c-a)
        for k in range(3): np.add.at(n,s.tri[:,k],q)
        return n/np.maximum(np.linalg.norm(n,axis=1,keepdims=True),1e-9)
class Poses:
    def __init__(s,D):
        b=json.load(open(D/'bones.json')); inv=np.fromfile(D/'inverse','<f4').reshape(-1,4,4).transpose(0,2,1).astype(float); rest=np.linalg.inv(inv)
        s.pivot=np.array([rest[b.index('mixamorig:'+n)][:3,3] for n in BONES])*1000; s.elbow=np.array([rest[b.index('mixamorig:'+n)][:3,3] for n in ('LeftForeArm','RightForeArm')])*1000
        T=np.fromfile(D/'arms.bin','<f4').reshape(-1,8,4,4).transpose(0,1,3,2).astype(float); T[...,:3,3]*=1000; s.T=T[:,[2,4,3,5]]; s.index=json.load(open(D/'arms.json'))
def blend(t,T):
    A=np.eye(4)[None]*(1-t.W.sum(1))[:,None,None]+np.einsum('vk,kij->vij',t.W,T); return A
def unskin(t,T,Q):
    A=blend(t,T); return np.linalg.solve(A[:,:3,:3],(Q-A[:,:3,3])[...,None])[...,0]
def write(t,P,path,N=None):
    v=t.v.copy(); N=t.normals(P) if N is None else N; v[t.ids,:3]=P[t.to[t.ids]]/1000; v[t.ids,3:6]=N[t.to[t.ids]]
    d=dict(t.d); d['vertices']=v.astype('<f4').tobytes(); plistlib.dump(d,open(path,'wb'),fmt=plistlib.FMT_BINARY)

def bump(x): return np.exp(-x*x)
def turn(a,b):
    """Shortest rotation from direction a to b."""
    v=np.cross(a,b); c=float(a@b); K=np.array([[0,-v[2],v[1]],[v[2],0,-v[0]],[-v[1],v[0],0]]); return np.eye(3)+K+K@K/max(1+c,.06)
class Drape:
    """Sleeve and side of the short tee for one arm pose, in the bind frame of Spine2 (mm).
    Computed for her left arm. The right arm is the mirror image."""
    LENGTH=79.2
    def __init__(s,t,pos):
        s.t=t; s.pos=pos; m=len(t.P); uv=np.zeros((m,2)); fr=np.zeros(m,bool); fr[t.to[np.unique(t.part['fray'])]]=True
        sl=t.ids[t.v[t.ids,7]>.69]; sl=sl[~np.isin(sl,np.unique(t.part['fray']))]
        U=t.v[sl,6]*2048; uv[t.to[sl]]=np.c_[((U%1024)-16)/992,(t.v[sl,7]*1024-736)/384*110]
        f=np.unique(t.part['fray']); q=t.v[f]; free=q[:,7]>1e-4; uv[t.to[f[free]]]=np.c_[q[free,6]/230,s.LENGTH+3.2*q[free,7]]
        s.a=2*np.pi*uv[:,0]; s.c=uv[:,1]; s.side=[]
        # Outline of the shirt at each height, to keep a sleeve that crosses the chest in front of it.
        b=t.P[t.group==0]; s.rows=np.arange(800,936,6.); near=[b[np.abs(b[:,1]-h)<5] for h in s.rows]
        s.outline=np.array([(np.abs(q[:,0]).max(),q[:,2].max(),q[:,2].min()) for q in near])
        for k,sign in ((1,1.),(2,-1.)):
            sleeve=np.where(t.group==k)[0]; seam=np.where((t.ring==0)&(t.P[:,0]*sign>0))[0]; body=np.where((t.group==0)&(t.P[:,0]*sign>30))[0]
            o=np.argsort(s.a[seam]); s.side.append((sign,sleeve,seam[o],body))
    def frame(s,T,sign):
        M=np.diag([sign,1,1]); k=1 if sign>0 else 3
        A=s.pos.pivot[k]*[sign,1,1]; E=s.pos.elbow[0 if sign>0 else 1]*[sign,1,1]; d0=(E-A)/np.linalg.norm(E-A)
        R=M@T[k][:3,:3]@M; a=M@(T[k][:3,:3]@s.pos.pivot[k]+T[k][:3,3]); d=R@d0; Q=turn(d0,d)
        e1=np.array([.56,.83,0]); e1-=d0*(e1@d0); e1/=np.linalg.norm(e1); e1=Q@e1
        # The short underside of the sleeve belongs to the armpit, also when the arm crosses the chest.
        pit=np.array([60.,870.,-20.])-(a+45*d); pit-=d*(pit@d); reach=np.linalg.norm(pit); w=float(ease(6,30,reach)); e1=e1*(1-w)-pit/max(reach,1e-6)*w; e1-=d*(e1@d); e1/=np.linalg.norm(e1); e2=np.cross(d,e1)
        psi=np.degrees(np.arccos(np.clip(-d[1],-1,1))); up=ease(24,105,psi)
        S=T[k-1]; clav=M@(S[:3,:3]@s.pos.pivot[k]+S[:3,3])-A
        return A,a,d,e1,e2,up,clav,psi
    def ring(s,a,up):
        """Half axes of the cuff around the arm. The cloth rests on top of a raised arm and hangs open below."""
        sn=np.sin(a); top=np.clip(sn,0,1); low=np.clip(-sn,0,1); mid=1-top-low
        r1=np.where(sn>=0,30.5-9.0*up,21.4+11.5*up); r2=np.where(np.cos(a)>=0,32.5,28.5)-1.5*up
        return r1,r2
    def hem(s,a,up): sn=np.sin(a); return 66.0+up*np.where(sn>=0,11*sn,19*sn)
    def __call__(s,T):
        t=s.t; P=t.P.copy(); out=blend(t,T); P=np.einsum('vij,vj->vi',out[:,:3,:3],P)+out[:,:3,3]
        for sign,sleeve,seam,body in s.side:
            A,a0,d,e1,e2,up,clav,psi=s.frame(T,sign); M=np.array([sign,1,1.])
            axis=a0+np.array([0,0,.6])
            def press(X,w=1.):
                """Move cloth of the body out of the space the sleeve takes, towards the ribs."""
                q=X-axis; tt=q@d; x1=q@e1; x2=q@e2; ang=np.arctan2(x1,x2); r1,r2=21.2+11.5*up,np.where(x2>=0,32.5,28.5)
                full=ease(10,30,tt)*ease(112,78,tt); r1=(r1*ease(4,28,tt)+2.6)*full+1e-3
                h=np.sqrt(np.clip(1-(x2/r2)**2,0,1)); depth=x1+r1*h*(x1<8)       # how far inside, along e1
                soft=2.2; push=soft*np.log1p(np.exp(np.clip(depth/soft,-30,30)))*(h>0)*ease(1.12,.8,np.abs(x2)/r2)*full*ease(30,46,X[:,0])*ease(20,6,x1)*(1-.85*up)
                return X-e1*(push*w)[:,None]*np.array([1,.25,1])
            def clear(X):
                """A lifted arm carries the shirt on it. Keep the cloth at the shoulder outside the arm, but
                never so far that it comes through the sleeve on top of it."""
                q=X-axis; tt=q@d; n=q-d*tt[:,None]; l=np.linalg.norm(n,axis=1); k=1.6*np.log1p(np.exp(np.clip((17.5-l)/1.6,-30,30)))
                return X+n/np.maximum(l,1e-6)[:,None]*(k*ease(4,14,tt)*ease(34,20,tt)*ease(24,62,psi))[:,None]
            rest=t.P[seam]*M; ss=np.sin(s.a[seam]); follow=(.82+.18*np.clip(ss,-1,1))[:,None]
            lift=np.clip(up-.45,0,1)*np.array([-5.,9.,0])
            seat=rest+clav*follow+lift*(.5+.5*ss)[:,None]; seat=clear(press(seat)); P[seam]=seat*M
            # body cloth between the seam and the ribs follows the seam smoothly
            B=t.P[body]*M; dist=np.sqrt(((B[:,None]-rest[None])**2).sum(2)); n=dist.argmin(1); near=dist[np.arange(len(B)),n]
            w=np.exp(-dist**2/(2*9.**2)); w/=np.maximum(w.sum(1,keepdims=True),1e-9); drift=w@(rest+clav*follow+lift*(.5+.5*ss)[:,None]-rest)
            keep=t.ring[body]>0; fall=np.exp(-(near/26)**2)[:,None]; new=clear(press(B+drift*fall))
            blendw=np.maximum(ease(34,50,B[:,0]),ease(24,62,psi)*ease(30,38,B[:,0]))[:,None]; base=B; new=base+(new-base)*blendw; P[body[keep]]=(new*M)[keep]
            # ---- the sleeve: a curve from each point of the seam to the cuff
            ang=s.a[sleeve]; f=np.clip(s.c[sleeve]/s.LENGTH,0,None); g=np.r_[s.a[seam]-2*np.pi,s.a[seam],s.a[seam]+2*np.pi]; G=np.r_[seat,seat,seat]
            start=np.stack([np.interp(ang,g,G[:,k]) for k in range(3)],1); r1,r2=s.ring(ang,up); sn,cs=np.sin(ang),np.cos(ang)
            wander=.9*np.sin(3*ang+sign)+.55*np.sin(7*ang+1.3*sign)+.3*np.sin(16*ang+.6)
            end=axis+d*(s.hem(ang,up)+wander)[:,None]+e1*(r1*sn)[:,None]+e2*(r2*cs)[:,None]
            span=np.linalg.norm(end-start,axis=1,keepdims=True); top=np.clip(sn,0,1)[:,None]; low=np.clip(-sn,0,1)[:,None]
            out0=np.array([.80,-.60,0])*top+(d*.7+np.array([.25,-.3,0]))*low+(np.array([.62,-.45,0]))*(1-top-low)+np.array([0,0,1.])*(.30*cs)[:,None]
            out0/=np.linalg.norm(out0,axis=1,keepdims=True); m0=out0*span*(1.0+.05*top); m1=d*span*(.95)
            u=np.clip(f,0,1)[:,None]; v=u*(1+.10*top*(1-u)); h=lambda x:((1+2*x)*(1-x)**2,x*(1-x)**2,x*x*(3-2*x),x*x*(x-1))
            b=h(v); X=start*b[0]+m0*b[1]+end*b[2]+m1*b[3]; X+=d*(np.maximum(f-1,0)*s.LENGTH)[:,None]
            q=X-axis; n=q-d*(q@d)[:,None]; n/=np.maximum(np.linalg.norm(n,axis=1,keepdims=True),1e-6)
            X+=n*s.folds(ang,f,up,sign)[:,None]
            # An arm that reaches forward or across takes its sleeve over the shirt, not through it.
            across=float(ease(0,.5,.9*abs(d[2])-.8*d[0]+.1))
            if across>0:
                w,fr,bk=[np.interp(X[:,1],s.rows,s.outline[:,k]) for k in range(3)]; mid=(fr+bk)/2; half=(fr-bk)/2
                e=np.sqrt((X[:,0]/(w+2.5))**2+((X[:,2]-mid)/(half+2.5))**2); grow=np.maximum(0,1/np.maximum(e,.2)-1)*across*ease(.02,.22,f)*ease(960,940,X[:,1])
                X[:,0]+=X[:,0]*grow; X[:,2]+=(X[:,2]-mid)*grow
            # never inside the arm
            q=X-axis; tt=q@d; n=q-d*tt[:,None]; l=np.linalg.norm(n,axis=1); R=21.0; k=1.2*np.log1p(np.exp(np.clip((R-l)/1.2,-30,30))); X+=n/np.maximum(l,1e-6)[:,None]*(k*ease(18,36,tt))[:,None]
            P[sleeve]=X*M
        return P
    def folds(s,a,f,up,sign): return sleeve_folds(np.degrees(a)%360,f,up,sign)

def feature(T, pos, side):
    """Arm rotation as a vector and the travel of the collarbone. The right arm is mirrored."""
    k=1 if side>0 else 3; R=T[:,k,:3,:3]; w=np.arccos(np.clip((np.trace(R,axis1=1,axis2=2)-1)/2,-1,1)); a=np.stack([R[:,2,1]-R[:,1,2],R[:,0,2]-R[:,2,0],R[:,1,0]-R[:,0,1]],1)*(w/np.maximum(2*np.sin(w),1e-5))[:,None]
    c=(np.einsum('fij,j->fi',T[:,k-1,:3,:3],pos.pivot[k])+T[:,k-1,:3,3]-pos.pivot[k])/40
    return np.concatenate([a*([1,1,1] if side>0 else [1,-1,-1]),c*([1,1,1] if side>0 else [-1,1,1])],1)
def mirror(T):
    M=np.diag([-1.,1,1,1]); return M@T[:,[2,3,0,1]]@M
def spread(x,n):
    i=[int(np.argmin(((x-x[0])**2).sum(1)))]; d=((x-x[i[0]])**2).sum(1)
    while len(i)<n: j=int(d.argmax()); i.append(j); d=np.minimum(d,((x-x[j])**2).sum(1))
    return np.array(i)
def bake(poses, cut, out, samples=760, parts=26, sigma=.62, ridge=1e-3, still=.10):
    t=Tee(cut); pos=Poses(poses); D=Drape(t,pos); stand=pos.T[0]; P0=D(stand); base=unskin(t,stand,P0); A0=blend(t,stand); N0=t.normals(P0)
    n0=np.linalg.solve(A0[:,:3,:3],N0[...,None])[...,0]; n0/=np.linalg.norm(n0,axis=1,keepdims=True); write(t,base,out/'tee.mesh',n0)
    pool=np.concatenate([pos.T,mirror(pos.T)]); x=feature(pool,pos,1); keep=spread(x,samples); rng=np.random.default_rng(5); test=rng.choice(len(pool),160,replace=False)
    def solve(T):
        # her left arm in pose T, the right arm in its mirror image
        both=T.copy(); both[2:]=mirror(T[None])[0][2:]; P=D(both); A=blend(t,both); d=unskin(t,both,P)-base; n=np.linalg.solve(A[:,:3,:3],t.normals(P)[...,None])[...,0]; n/=np.maximum(np.linalg.norm(n,axis=1,keepdims=True),1e-9); return np.concatenate([d,(n-n0)*SCALE],1),A
    SCALE=8.; data=np.array([solve(T)[0] for T in pool[keep]]); x0=feature(stand[None],pos,1); xs=x[keep]; blob=b''
    K=np.exp(-((xs[:,None]-xs[None])**2).sum(2)/(2*sigma**2)); K[np.diag_indices(len(K))]+=ridge; k0=np.exp(-((x0-xs)**2).sum(1)/(2*sigma**2)); worst=[]
    for s in (1,-1):
        move=np.abs(data[...,:3]).max((0,2))>.03; ids=np.where(move&(t.P[:,0]*s>0))[0]; Y=data[:,ids].reshape(len(keep),-1); G=Y@Y.T; e,u=np.linalg.eigh(G); o=np.argsort(e)[::-1][:parts]; e,u=e[o],u[:,o]
        B=(Y.T@u/np.sqrt(e)).T; C=u*np.sqrt(e); W=np.linalg.solve(K,C); zero=k0@W; err=[]
        for T in pool[test]:
            q=feature(T[None],pos,1); k=np.exp(-((q-xs)**2).sum(1)/(2*sigma**2)); c=k@W-zero*np.exp(-((q-x0)**2).sum()/(2*still**2)); f,A=solve(T); r=(c@B).reshape(-1,6)-f[ids]; err.append(np.linalg.norm(np.einsum('vij,vj->vi',A[ids][:,:3,:3],r[:,:3]),axis=1))
        err=np.array(err); worst.append(err); points=t.ids[np.isin(t.to[t.ids],ids)]; at={v:i for i,v in enumerate(ids)}; row=np.array([at[t.to[v]] for v in points])
        Q=B.reshape(parts,-1,6)[:,row]/np.array([1000]*3+[SCALE]*3); lim=np.abs(Q).max((1,))[:,[0,1,2,3,4,5]]; lim=np.stack([lim[:,:3].max(1),lim[:,3:].max(1)],1)/32767; q=np.rint(Q/np.repeat(lim,3,1)[:,None]).astype('<i2')
        blob+=struct.pack('<3i',len(points),len(keep),parts)+points.astype('<u4').tobytes()+W.astype('<f4').tobytes()+zero.astype('<f4').tobytes()+lim.astype('<f4').tobytes()+q.tobytes()
        print('left' if s>0 else 'right',len(points),'points, error rms %.2f p99 %.2f max %.2f mm'%(np.sqrt((err**2).mean()),np.percentile(err,99),err.max()),'lost',round(float(1-e.sum()/np.trace(G)),5))
    pivot=np.r_[pos.pivot[0],pos.pivot[2]]/1000
    (out/'tee-sleeves.bin').write_bytes(struct.pack('<2i2f',0x31564C53,len(keep),sigma,still)+x0.astype('<f4').tobytes()+xs.astype('<f4').tobytes()+pivot.astype('<f4').tobytes()+blob)
    return worst


if __name__ == '__main__':
    bake(Path(sys.argv[1]),Path(sys.argv[2]),Path(sys.argv[3]))
