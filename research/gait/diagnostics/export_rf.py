"""Export fitted experimental sklearn Random Forest as a plain JSON reference."""
import sys,json,joblib,numpy as np
def export(source,path):
    art=joblib.load(source); model=art['rf']; scaler=art['scaler']
    params=art.get('params',{}).get('weak_RF_spacing',{})
    thr=art.get('thresholds',{}).get('weak_RF',params.get('threshold'))
    if thr is None: raise ValueError("Missing RF threshold")
    out={'format':'way.experimental.walking_rf','version':1,'feature_version':1,'sample_rate_hz':50,'training':'Weak peak-proposal labels selected using ground truth trial counts; not footfall labels','warning':'Offline-only comparator; noncausal zero-phase preprocessing; not production validated','score_threshold':thr,'candidate_spacing_s':params.get('gap_seconds',.28),'scaler_mean':scaler.mean_.tolist(),'scaler_scale':scaler.scale_.tolist(),'feature_count':int(model.n_features_in_),'trees':[]}
    for est in model.estimators_:
        t=est.tree_; prob=t.value[:,0,1]/np.maximum(t.value[:,0,:].sum(axis=1),1e-12)
        out['trees'].append(dict(left=t.children_left.tolist(),right=t.children_right.tolist(),feature=t.feature.tolist(),threshold=t.threshold.tolist(),probability=prob.tolist()))
    with open(path,'w') as f:json.dump(out,f,separators=(',',':'),allow_nan=False)
    # Numeric prediction parity on input vectors, not performance evaluation.
    rng=np.random.default_rng(42); X=rng.normal(0,1,(100,model.n_features_in_))*scaler.scale_+scaler.mean_
    Z=((X-scaler.mean_)/scaler.scale_).astype(np.float32)
    def plain_predict(z):
        proba=np.zeros(len(z))
        for tree in out['trees']:
            for i,row in enumerate(z):
                k=0
                while tree['left'][k]>=0:
                    k=tree['left'][k] if row[tree['feature'][k]]<=tree['threshold'][k] else tree['right'][k]
                proba[i]+=tree['probability'][k]
        return proba/len(out['trees'])
    err=np.max(np.abs(plain_predict(Z)-model.predict_proba(scaler.transform(X))[:,1]))
    assert err<1e-10,err
    print('RF JSON parity (synthetic input feature vectors only):',err)
if __name__=='__main__':export(sys.argv[1],sys.argv[2])
