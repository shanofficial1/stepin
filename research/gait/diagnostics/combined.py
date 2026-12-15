from experiment import *
import time
from pathlib import Path
from sklearn.metrics import pairwise_distances
from scipy.special import logsumexp
MODELS=['peak_threshold','positive_OCSVM','positive_DTW','weak_RF','count_logistic']
# All candidate labels for template/RF are WEAK, created by top prominence matching trial count.
# Used only in training. Never considered footfall ground truth.
def weak_pos(t):
    return np.argsort(-t['prior'])[:t['actual']]
def concat(ts,field='X'):
    return np.concatenate([t[field] for t in ts if len(t[field])],axis=0)
def dtw(A,B,band=4):
    # batched shape comparison with Sakoe-Chiba band
    A=A.reshape(-1,31,3); B=B.reshape(-1,31,3)
    n,m=len(A),len(B); prev=[np.full((n,m),np.inf) for _ in range(32)]
    prev[0]=np.zeros((n,m))
    for i in range(1,32):
        cur=[np.full((n,m),np.inf) for _ in range(32)]
        for j in range(max(1,i-band),min(31,i+band)+1):
            cost=np.mean((A[:,None,i-1,:]-B[None,:,j-1,:])**2,axis=2)
            cur[j]=cost+np.minimum(np.minimum(prev[j],cur[j-1]),prev[j-1])
        prev=cur
    return np.sqrt(prev[31]/31)
def fit_count(ts,Xs):
    # Multiple-instance count loss: sum of event probabilities should match verified trial count.
    # Each stationary candidate is known negative; exact individual walking events are not asserted.
    inds=[];cursor=0
    for t in ts:
        inds.append(np.arange(cursor,cursor+len(t['X'])))
        cursor+=len(t['X'])
    X=np.column_stack([Xs,np.ones(len(Xs))]); y=np.array([t['actual'] for t in ts])
    def loss(w):
        p=expit(X@w); gp=np.zeros_like(p); val=0.
        for i,idx in enumerate(inds):
            if not len(idx):continue
            d=p[idx].sum()-y[i]
            if y[i]==0:
                # penalize expected false count directly, in addition to squared count loss
                val+=np.mean(np.logaddexp(0,X[idx]@w))*5+ d*d/len(idx)
                gp[idx]+=2*d/len(idx)*p[idx]*(1-p[idx])+5*p[idx]/len(idx)
            else:
                val+=d*d/max(1,y[i])
                gp[idx]+=2*d/max(1,y[i])*p[idx]*(1-p[idx])
        val+=.30*np.dot(w[:-1],w[:-1])
        grad=X.T@gp;grad[:-1]+=.60*w[:-1]
        return val,grad
    # deterministic initialization, no test-derived parameters
    w0=np.zeros(X.shape[1]); w0[-1]=-1
    res=minimize(loss,w0,jac=True,method='L-BFGS-B',options={'maxiter':400})
    return res.x
def fit(train,allts,dtw_cache,neg_weight=2.):
    use=[t for t in train if len(t['X'])]
    X=concat(use); scaler=StandardScaler().fit(X)
    XX=scaler.transform(X)
    yi=np.concatenate([np.isin(np.arange(len(t['X'])),weak_pos(t)).astype(int) for t in use])
    pos=np.concatenate([t['X'][weak_pos(t)] for t in use if t['actual']>0],axis=0)
    # Positive-only fit, threshold from training trials (negatives are calibration not SVM fit).
    ps=StandardScaler().fit(pos); oc=OneClassSVM(nu=.1,gamma='scale').fit(ps.transform(pos))
    rf=RandomForestClassifier(n_estimators=140,max_depth=5,min_samples_leaf=4,class_weight='balanced',random_state=42,n_jobs=1).fit(XX,yi)
    w=fit_count(use,XX)
    tpl_ids=[k for t in train if t['actual']>0 for k in t['tpl_ids']]
    scores={}
    for t in allts:
        if not len(t['X']):
            scores[t['name']]={m:np.array([]) for m in MODELS};continue
        s=scaler.transform(t['X']); ds=dtw_cache[t['name']][:,tpl_ids].copy()
        # For training scores don't let DTW retrieve exact template from same recording.
        self_idx=[i for i,x in enumerate(tpl_ids) if x in t.get('tpl_ids',[])]
        if self_idx:ds[:,self_idx]=np.inf
        ds=np.sort(ds,axis=1)[:,:min(3,len(tpl_ids))]
        scores[t['name']]=dict(peak_threshold=t['prior'],positive_OCSVM=oc.decision_function(ps.transform(t['X'])),positive_DTW=-np.mean(ds,axis=1),weak_RF=rf.predict_proba(s)[:,1],count_logistic=expit(np.column_stack([s,np.ones(len(s))])@w))
    th={}
    for method in MODELS:
        values=np.concatenate([scores[t['name']][method] for t in train])
        values=values[np.isfinite(values)]
        cand=np.r_[np.quantile(values,np.linspace(0,1,501)),max(values)+1e-7]
        # fixed primary objective: 2 penalty per stationary false count and 1 per walking count error.
        def obj(threshold):
            cnt=[int(np.sum(scores[t['name']][method]>=threshold)) for t in train]
            m=metrics(train,cnt)
            return (m['absolute_error']+(neg_weight-1)*m['stationary_false'],m['stationary_false'],m['absolute_error'],-threshold)
        th[method]=float(min(cand,key=obj))
    art={'scaler':scaler,'positive_scaler':ps,'ocsvm':oc,'rf':rf,'count_weights':w,'thresholds':th,'dtw_templates':np.concatenate([t['templates'][weak_pos(t)] for t in train if t['actual']>0]),'model_features_version':1,'sampling_rate':50,'warning':'Experimental only. Weak candidate labels and trial-count supervised models; offline noncausal preprocessing.'}
    return scores,th,art
def counts(scores,th,t):
    return {m:int(np.sum(scores[t['name']][m]>=th[m])) for m in MODELS}
def run(root,out):
    os.makedirs(out,exist_ok=True)
    trials=load(root)
    for t in trials:extract(t)
    new=[t for t in trials if t['source']=='new']; old=[t for t in trials if t['source']=='old']
    idx=0;tpl=[]
    for t in trials:
        t['tpl_ids']=[]
        if (t['source']=='new' or not t['inferred']) and t['actual']>0:
            x=t['templates'][weak_pos(t)];t['tpl_ids']=list(range(idx,idx+len(x)));idx+=len(x);tpl.append(x)
    T=np.concatenate(tpl)
    cache={}
    for t in trials:
        cache[t['name']]=dtw(t['templates'],T) if len(t['templates']) else np.empty((0,len(T)))
    print('DTW cache ready',flush=True)
    records=[]
    for i,t in enumerate(new):
        train=[a for j,a in enumerate(new) if j!=i]+[a for a in old if not a['inferred']]
        scores,th,_=fit(train,[*train,t],cache)
        c=counts(scores,th,t)
        records.append(dict(evaluation='new_LOTO',**{k:t[k] for k in ['name','label','actual','native','inferred','duration']},**c))
        print('LOTO',i,t['label'],t['actual'],c,flush=True)
    scores,th,art=fit(new+[a for a in old if not a['inferred']],trials,cache)
    print('FULL NEW thresholds',th,flush=True)
    for t in old:
        if not t['inferred']:continue
        c=counts(scores,th,t);records.append(dict(evaluation='archive_inferred_only',**{k:t[k] for k in ['name','label','actual','native','inferred','duration']},**c))
        print('ARCHIVE',t['label'],t['actual'],c,flush=True)
    df=pd.DataFrame(records);df.to_csv(out+'/trial_results.csv',index=False)
    result=[]
    for label, sub in [('new_LOTO',df[df.evaluation=='new_LOTO']),('archive_inferred_only',df[df.evaluation=='archive_inferred_only']),('archive_explicit',df[(df.evaluation=='archive_inferred_only') & (~df.inferred)])]:
        if not len(sub):continue
        tt=[dict(actual=n) for n in sub.actual]
        for method in [*MODELS]+(['native'] if label=='new_LOTO' else []):
            met=metrics(tt,sub[method]);result.append(dict(evaluation=label,model=method,**met))
    print(pd.DataFrame(result).to_string(index=False),flush=True)
    pd.DataFrame(result).to_csv(out+'/summary.csv',index=False)
    joblib.dump(art,out+'/experimental_models.joblib',compress=3)
if __name__=='__main__':
    run(sys.argv[1],sys.argv[2])
