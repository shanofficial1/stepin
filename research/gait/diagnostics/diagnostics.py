"""Independent archived native/counter check and RF held-out candidate diagnostics.

No individual positive footfalls are asserted; only trial count labels.
"""
from experiment import *
from models import weak_pos,concat
from scipy.spatial.transform import Slerp
from pathlib import Path
def rf_diagnostics(trials,out):
    new=[t for t in trials if t['source']=='new']
    old=[t for t in trials if t['source']=='old' and not t['inferred']]
    rows=[];candidates=[]
    for k,t in enumerate(new):
        train=[a for j,a in enumerate(new) if k!=j]+old
        use=[a for a in train if len(a['X'])]
        x=concat(use);scaler=StandardScaler().fit(x)
        y=np.concatenate([np.isin(np.arange(len(a['X'])),weak_pos(a)).astype(int) for a in use])
        rf=RandomForestClassifier(n_estimators=140,max_depth=5,min_samples_leaf=4,class_weight='balanced',random_state=42,n_jobs=1).fit(scaler.transform(x),y)
        train_scores=[rf.predict_proba(scaler.transform(a['X']))[:,1] if len(a['X']) else np.array([]) for a in train]
        vals=np.concatenate(train_scores)
        choices=np.r_[np.quantile(vals,np.linspace(0,1,501)),max(vals)+1e-7]
        def rank(th):
            met=metrics(train,[int(np.sum(s>=th)) for s in train_scores])
            return (met['absolute_error']+met['stationary_false'],met['stationary_false'],met['absolute_error'],-th)
        threshold=float(min(choices,key=rank))
        scores=rf.predict_proba(scaler.transform(t['X']))[:,1] if len(t['X']) else np.array([])
        accepted=scores>=threshold; ts=t['t'][t['inds']]; gap=np.diff(ts[accepted])
        vals=np.sort(scores)[::-1]; n=t['actual']
        s10=vals[n-1] if n and len(vals)>=n else np.nan
        after=vals[n] if n<len(vals) else np.nan
        rows.append(dict(name=t['name'],activity=t['label'],actual_steps=n,candidates=len(scores),accepted=int(accepted.sum()),threshold=threshold,max_score=max(scores,default=np.nan),median_score=np.median(scores) if len(scores) else np.nan,nth_highest_score=s10,next_score=after,accepted_timestamps_seconds=';'.join(f'{v:.3f}' for v in ts[accepted]),min_accepted_gap_seconds=min(gap,default=np.nan),median_accepted_gap_seconds=np.median(gap) if len(gap) else np.nan,accepted_gap_below_0_45s=int((gap<.45).sum())))
        for ix,ti,score,prom,yes in zip(t['inds'],ts,scores,t['prior'],accepted):
            candidates.append(dict(name=t['name'],activity=t['label'],actual_trial_count=n,time_seconds=ti,score=score,threshold=threshold,prominence=prom,accepted=bool(yes)))
    pd.DataFrame(rows).to_csv(out/'rf_heldout_diagnostics.csv',index=False)
    pd.DataFrame(candidates).to_csv(out/'rf_heldout_candidates.csv',index=False)
    print(pd.DataFrame(rows)[['activity','actual_steps','candidates','accepted','threshold','max_score','nth_highest_score','min_accepted_gap_seconds']].round(3).to_string(index=False))

def native_and_timing(root,out,trials):
    prior={t['name']:t for t in trials if t['source']=='old'}; rows=[]; seen=set()
    for name in sorted(glob.glob(root+'/*.jsonl*')):
        data=open(name,'rb').read();h=hashlib.sha256(data).hexdigest()
        if h in seen:continue
        seen.add(h); name=os.path.basename(name); t=prior[name]
        m=json.loads(data.splitlines()[0]);end=m['endNanos'];st=m['startNanos']
        a=[json.loads(l)['stepAnalysis'] for l in data.splitlines()[1:] if l.lstrip().startswith(b'{"stepAnalysis"')][0]
        refs=a.get('nativeReferences',{}).get('readings',[])
        det=[r for r in refs if r.get('sensor')=='detector']
        in_window=[r for r in det if st<=r['timestampNanos']<=end]
        rows.append(dict(name=name,activity=t['label'],actual_steps=t['actual'],inferred=t['inferred'],native_all=len(det),native_in_window=len(in_window),archived_revision=a.get('detectorRevision'),archived_revision2_accepted=a.get('acceptedSteps'),revision4_logged=any(x.get('revision')==4 for x in a.get('algorithms',[]))))
    old=pd.DataFrame(rows);old.to_csv(out/'archive_reference_counts.csv',index=False)
    for col in ['native_in_window','archived_revision2_accepted']:
        vals=metrics([{'actual':n} for n in old.actual_steps],old[col])
        print('ARCHIVE',col,vals)
    timing=[]; all_lateness=[]; all_arrival=[]
    with zipfile.ZipFile(root+'/way-walking-dataset.zip') as z:
        for name in z.namelist():
            rr=[json.loads(l) for l in z.open(name)];m=rr[0];st=m['startNanos'];en=m['endNanos']
            e=[r for r in rr[1:] if r.get('sensor') in SENSORS]
            stamps=np.array([r['timestampNanos'] for r in e],dtype=np.int64); arrivals=np.array([r['arrivalNanos'] for r in e],dtype=np.int64)
            high=np.maximum.accumulate(stamps)
            lateness=(high-stamps)/1e6; all_lateness.extend(lateness);all_arrival.extend((arrivals-stamps)/1e6)
            qrows=[r for r in e if r['sensor']=='rotationVector']
            rt=np.array([r['timestampNanos'] for r in qrows],dtype=np.int64)
            order=np.argsort(rt);rt=rt[order]; rt,i=np.unique(rt,return_index=True)
            q=np.array([qrows[order[j]]['values'][:4] for j in i]);q/=np.linalg.norm(q,axis=1)[:,None]
            interp=Slerp((rt-st)/1e9,Rotation.from_quat(q))
            lastq=None;lastg=None;ageq=[];ageg=[];vert_error=[]
            for r in e:
                ts=r['timestampNanos']
                if r['sensor']=='rotationVector':lastq=r
                elif r['sensor']=='gyroscope':lastg=r
                elif r['sensor']=='linearAcceleration':
                    if lastg:ageg.append((ts-lastg['timestampNanos'])/1e6)
                    if lastq:
                        ageq.append((ts-lastq['timestampNanos'])/1e6)
                        if rt[0]<=ts<=rt[-1]:
                            v=np.asarray(r['values'][:3]); qlast=np.array(lastq['values'][:4]); qlast/=np.linalg.norm(qlast)
                            past=Rotation.from_quat(qlast).apply(v)[2]
                            aligned=interp((ts-st)/1e9).apply(v)[2]
                            vert_error.append(abs(past-aligned))
            ageq=np.array(ageq); ageg=np.array(ageg);v=np.array(vert_error)
            timing.append(dict(name=name,activity=m['activityLabel'],actual_steps=m['actualSteps'],events=len(e),timestamp_backwards_adjacent=int((np.diff(stamps)<0).sum()),late_to_previous_max=int((stamps<high).sum()),lateness_max_ms=float(lateness.max()),lateness_gt_20_ms=int((lateness>20).sum()),lateness_gt_40_ms=int((lateness>40).sum()),arrival_backwards=int((np.diff(arrivals)<0).sum()),arrival_delay_p95_ms=np.quantile((arrivals-stamps)/1e6,.95),arrival_delay_p99_ms=np.quantile((arrivals-stamps)/1e6,.99),rotation_last_callback_age_p95_ms=np.quantile(ageq,.95),rotation_last_callback_future_pct=100*np.mean(ageq<0),rotation_last_callback_age_gt_40ms_pct=100*np.mean(ageq>40),gyro_last_callback_age_gt_40ms_pct=100*np.mean(ageg>40),vertical_abs_error_p95_mps2=np.quantile(v,.95),vertical_abs_error_max_mps2=np.max(v),batch_fields_present=any('batchNanos' in r or 'batchId' in r for r in e)))
    df=pd.DataFrame(timing);df.to_csv(out/'sensor_timing_audit.csv',index=False)
    a=np.array(all_arrival);l=np.array(all_lateness)
    (out/'timing_summary.json').write_text(json.dumps(dict(events=len(l),late_events=int((l>0).sum()),trials_with_late_events=int((df.late_to_previous_max>0).sum()),lateness_p95_ms=float(np.quantile(l,.95)),lateness_p99_ms=float(np.quantile(l,.99)),lateness_max_ms=float(l.max()),late_gt_20ms=int((l>20).sum()),late_gt_40ms=int((l>40).sum()),late_gt_60ms=int((l>60).sum()),arrival_p50_ms=float(np.quantile(a,.5)),arrival_p95_ms=float(np.quantile(a,.95)),arrival_p99_ms=float(np.quantile(a,.99)),arrival_max_ms=float(a.max()),actual_batch_fields_present=int(df.batch_fields_present.sum())),indent=2))
    print(df[['activity','late_to_previous_max','arrival_delay_p95_ms','rotation_last_callback_age_gt_40ms_pct','vertical_abs_error_p95_mps2','vertical_abs_error_max_mps2']].round(3).to_string(index=False))
def threshold_sensitivity(out):
    d=pd.read_csv(out/'rf_heldout_candidates.csv')
    truth=d.groupby('name',sort=False).actual_trial_count.first()
    rows=[]
    for delta in [0,.05,.10,.15,.20,.30,.40,.60]:
        ct=d.assign(pred=(d.score>=d.threshold-delta).astype(int)).groupby('name',sort=False).pred.sum()
        y=truth.loc[ct.index]
        row=dict(threshold_reduction=delta,walking_counts=int(ct[y>0].sum()),stationary_false=int(ct[y==0].sum()),absolute_error=int((ct-y).abs().sum()))
        for a in ['Slow walking','Walking while shaking','Walking while rotating','Single genuine step','Fast walking']:
            name=d[d.activity==a].name.iloc[0];row[a]=int(ct[name])
        rows.append(row)
    pd.DataFrame(rows).to_csv(out/'threshold_sensitivity.csv',index=False)
    print(pd.DataFrame(rows).to_string(index=False))
if __name__=='__main__':
    root=sys.argv[1];out=Path(sys.argv[2]);out.mkdir(parents=True,exist_ok=True)
    tr=load(root)
    for t in tr:extract(t)
    native_and_timing(root,out,tr)
    rf_diagnostics(tr,out)
    threshold_sensitivity(out)
