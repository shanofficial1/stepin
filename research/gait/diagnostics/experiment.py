import json, zipfile, glob, hashlib, collections, os, sys
import numpy as np, pandas as pd
from scipy.signal import butter, sosfiltfilt, find_peaks, peak_prominences
from scipy.spatial.transform import Rotation
from scipy.optimize import minimize
from scipy.special import expit
from sklearn.preprocessing import StandardScaler
from sklearn.ensemble import RandomForestClassifier
from sklearn.svm import OneClassSVM
import joblib
FS=50
# Extract only common sensors. No angle/participant/activity/count or native step measurements in input features.
SENSORS=['accelerometer','linearAcceleration','gyroscope','rotationVector']
def parse(data,source,name):
    rows=[json.loads(l) for l in data.splitlines() if l.strip()]
    m=rows[0]; streams=collections.defaultdict(list)
    for r in rows[1:]:
        if isinstance(r,list) and len(r)>=6 and r[0] in SENSORS:
            streams[r[0]].append((r[1],r[4:]))
        elif isinstance(r,dict) and r.get('sensor') in SENSORS and r.get('type')=='sample':
            streams[r['sensor']].append((r['timestampNanos'],r['values']))
    st=m['startNanos']; end=m['endNanos']
    series={}
    for k in SENSORS:
        a=sorted(streams[k],key=lambda r:r[0]); t=np.array([r[0] for r in a],dtype=np.int64)
        t,idx=np.unique(t,return_index=True); vals=[a[i][1] for i in idx]
        if k=='rotationVector':
            q=[]
            for v in vals:
                v=np.asarray(v); p=v[:3]; w=v[3] if len(v)>3 else np.sqrt(max(0,1-p@p))
                x=np.r_[p,w]; x=x/np.linalg.norm(x)
                if q and np.dot(q[-1],x)<0:x=-x
                q.append(x)
            vals=q
        else: vals=[v[:3] for v in vals]
        series[k]=((t-st)/1e9,np.array(vals,float))
    t0=max(0,max(v[0][0] for v in series.values())); t1=min((end-st)/1e9,min(v[0][-1] for v in series.values()))
    t=np.arange(t0,t1,1/FS)
    a,l,g,q=[np.column_stack([np.interp(t,u,v[:,j]) for j in range(v.shape[1])]) for u,v in series.values()]
    q/=np.linalg.norm(q,axis=1)[:,None]
    world=Rotation.from_quat(q).apply(l)
    # Use yaw-independent features; accessory angles not features.
    signals=np.column_stack([world[:,2],np.linalg.norm(world[:,:2],axis=1),np.linalg.norm(l,axis=1),np.linalg.norm(g,axis=1),np.linalg.norm(a,axis=1)-9.81])
    f=sosfiltfilt(butter(2,[.5,5],btype='bandpass',fs=FS,output='sos'),signals,axis=0)
    label=m.get('activityLabel',m.get('label'))
    actual=m.get('actualSteps')
    # Unknown counts retained only as explicitly designated zero/nonwalking or inferred in supplementary evaluation.
    neg=bool(source=='old' and any(x in label.lower() for x in ['stationary','shaking','shivering','rotation']) and 'walking' not in label.lower())
    inferred=actual is None
    if actual is None:
        if neg:actual=0
        elif label.lower()=='single step':actual=1
        elif label.lower()=='two steps':actual=2
    if actual is None: return None
    native=sum(isinstance(r,dict) and r.get('sensor')=='stepDetector' and r.get('type')=='sample' for r in rows[1:]) if source=='new' else None
    return dict(name=name,source=source,label=label,actual=actual,inferred=inferred,t=t,signals=signals,f=f,gyro=g,linear=l,meta=m,native=native,duration=(end-st)/1e9)
def load(root):
    trials=[]
    with zipfile.ZipFile(root+'/way-walking-dataset.zip') as z:
        for n in z.namelist():
            trials.append(parse(z.read(n),'new',n))
    seen=set()
    for n in sorted(glob.glob(root+'/*.jsonl*')):
        data=open(n,'rb').read(); h=hashlib.sha256(data).hexdigest()
        if h in seen:continue
        seen.add(h);tr=parse(data,'old',os.path.basename(n))
        if tr:trials.append(tr)
    return trials
def extract(tr):
    f=tr['f']; sig=tr['signals']; t=tr['t']; g=tr['gyro']; lin=tr['linear']
    # candidate pool: union of local peaks of vertical, negative vertical, and linear magnitude.
    peaks=[]
    for c in [f[:,0],-f[:,0],f[:,2]]:
        ix,p=find_peaks(c,prominence=.20,distance=round(.18*FS))
        for i,prom in zip(ix,p['prominences']):
            peaks.append((i,prom))
    # NMS strongest across axes; no requirement of consecutive steps.
    selected=[]
    for i,v in sorted(peaks,key=lambda a:-a[1]):
        if all(abs(i-j)>=round(.28*FS) for j,_ in selected): selected.append((i,v))
    selected.sort()
    X=[];templates=[];prior=[];inds=[]
    for i,prom in selected:
        # local ±.30 s plus wider ±.80s. Need offline future context; not real-time validated.
        if i<15 or i+16>len(f):continue
        features=[np.log1p(prom)]
        for width in [15,40]:
            lo=max(0,i-width);hi=min(len(f),i+width+1)
            for mat in [f[lo:hi],sig[lo:hi]]:
                for j in range(mat.shape[1]):
                    x=mat[:,j]
                    features.extend([np.mean(x),np.std(x),np.max(x)-np.min(x), np.sqrt(np.mean(x*x)),np.quantile(np.abs(x),.9)])
            gy=g[lo:hi]
            # rotation axis coherence and directional energy
            e=np.mean(gy*gy,axis=0)
            features.extend([np.max(e)/(np.sum(e)+1e-8)])
            # gait vertical / horizontal proportions
            e=np.mean(f[lo:hi,:3]**2,axis=0)
            features.extend([e[0]/(e.sum()+1e-8)])
        # autocorr over 1.6s (nonmandatory context)
        x=f[max(0,i-40):min(len(f),i+41),0]; x=x-np.mean(x)
        den=np.dot(x,x)+1e-8
        ac=[np.dot(x[:-lag],x[lag:])/den for lag in range(15,min(len(x),56))]
        features.extend([max(ac,default=0),len(ac) and (np.argmax(ac)+15)/FS or 0])
        # Shape over +/-0.3 s (not assigned true footfalls).
        w=f[i-15:i+16,:3]
        templates.append((w/(np.sqrt(np.mean(w*w,axis=0))+0.25)).ravel())
        X.append(features); prior.append(prom); inds.append(i)
    tr.update(X=np.array(X),templates=np.array(templates),prior=np.array(prior),inds=np.array(inds))

def metrics(trials,counts):
    y=np.array([t['actual'] for t in trials]); c=np.asarray(counts); pos=y>0
    return dict(trials=len(y),walking_expected=int(y.sum()),walking_count=int(c[pos].sum()),stationary_false=int(c[~pos].sum()),absolute_error=int(np.abs(c-y).sum()),exact=int((c==y).sum()),mae=round(float(np.mean(np.abs(c-y))),2))
if __name__=='__main__':
    trials=load(sys.argv[1]); 
    for tr in trials:extract(tr)
    for t in trials:
        print(t['source'],t['label'],t['actual'],len(t['X']),np.round(np.quantile(t['prior'],[.25,.5,.75,.9]),2) if len(t['prior']) else '',t['native'],t['inferred'])
    print('n trials',len(trials))
    joblib.dump(trials,'/tmp/way_pattern/trials.joblib')
