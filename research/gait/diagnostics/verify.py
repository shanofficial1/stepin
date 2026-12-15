"""Reproducibility, data-contract and model-export checks (not field validation)."""
from experiment import *
import pathlib
def main(root,out):
    trials=load(root)
    for t in trials:extract(t)
    new=[t for t in trials if t['source']=='new']; old=[t for t in trials if t['source']=='old']
    assert len(new)==19 and len(old)==26
    assert sum(t['actual'] for t in new)==83
    assert sum(t['native'] for t in new if t['actual']==0)==61
    assert len({t['name'] for t in trials})==45
    assert all(np.isfinite(t['X']).all() for t in trials)
    assert all(len(t['inds'])==len(t['X']) and len(t['templates'])==len(t['X']) for t in trials)
    X=np.concatenate([t['X'] for t in trials if len(t['X'])])
    art=joblib.load(out+'/combined/experimental_models.joblib')
    ref=art['rf'].predict_proba(art['scaler'].transform(X))[:,1]
    with open(out+'/experimental_random_forest.json') as f:rf=json.load(f)
    Z=((X-np.asarray(rf['scaler_mean']))/rf['scaler_scale']).astype(np.float32)
    pred=np.zeros(len(Z))
    for t in rf['trees']:
        pos=np.zeros(len(Z),dtype=int)
        l=np.array(t['left']);r=np.array(t['right']);feat=np.array(t['feature']);th=np.array(t['threshold']);prob=np.array(t['probability'])
        while np.any(l[pos]>=0):
            idx=np.flatnonzero(l[pos]>=0);p=pos[idx]
            pos[idx]=np.where(Z[idx,feat[p]]<=th[p],l[p],r[p])
        pred += prob[pos]
    pred/=len(rf['trees'])
    maxerr=np.max(np.abs(pred-ref))
    assert maxerr<1e-10,(maxerr,len(X))
    print(f'Validated data counts, unique trials, finite features, and RF JSON parity on {len(X)} real candidate feature vectors (max abs error {maxerr:.3g}).')
    for sub in ['new_only','combined']:
        df=pd.read_csv(out+'/'+sub+'/trial_results.csv')
        d=df[df.evaluation=='new_LOTO']
        assert len(d)==19 and d.name.is_unique and d.actual.sum()==83
        summ=pd.read_csv(out+'/'+sub+'/summary.csv')
        for _,row in summ[summ.evaluation=='new_LOTO'].iterrows():
            met=metrics([dict(actual=x) for x in d.actual],d[row.model].values)
            for key in met: assert np.isclose(met[key],row[key]),(sub,row.model,key)
    print('Recomputed held-out summary metrics directly from exported trial counts.')
if __name__=='__main__':main(sys.argv[1],sys.argv[2])
