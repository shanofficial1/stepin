# Exploratory extension: confidence-ordered nonmaximum suppression at a training-calibrated step spacing.
from models import *
def suppress(t,sc,thr,seconds):
    cand=np.flatnonzero(sc>=thr)
    picked=[]; gap=seconds*FS
    for j in cand[np.argsort(-sc[cand],kind='stable')]:
        i=t['inds'][j]
        if all(abs(i-z)>=gap for z in picked):picked.append(i)
    return len(picked)
def run(root,out):
    os.makedirs(out,exist_ok=True)
    trials=load(root)
    for t in trials:extract(t)
    new=[t for t in trials if t['source']=='new']; old=[t for t in trials if t['source']=='old' and not t['inferred']]
    # Only weak RF/one-class score used; no DTW calculation necessary.
    methods=['weak_RF_spacing','OCSVM_spacing']
    def train_eval(train,test):
        use=[t for t in train if len(t['X'])]
        X=concat(use);scaler=StandardScaler().fit(X);XX=scaler.transform(X)
        yi=np.concatenate([np.isin(np.arange(len(t['X'])),weak_pos(t)).astype(int) for t in use])
        pos=np.concatenate([t['X'][weak_pos(t)] for t in use if t['actual']>0],axis=0)
        ps=StandardScaler().fit(pos); oc=OneClassSVM(nu=.1,gamma='scale').fit(ps.transform(pos))
        rf=RandomForestClassifier(n_estimators=140,max_depth=5,min_samples_leaf=4,class_weight='balanced',random_state=42,n_jobs=1).fit(XX,yi)
        scores={m:{} for m in methods}
        for t in train+test:
            x=t['X']
            scores[methods[0]][t['name']]=rf.predict_proba(scaler.transform(x))[:,1] if len(x) else np.array([])
            scores[methods[1]][t['name']]=oc.decision_function(ps.transform(x)) if len(x) else np.array([])
        params={}; output={}
        for m in methods:
            ss=scores[m];values=np.concatenate([ss[t['name']] for t in train])
            thresholds=np.r_[np.quantile(values,np.linspace(0,1,101)),max(values)+1e-7]
            def rank(params):
                threshold,gap=params
                cnt=[suppress(t,ss[t['name']],threshold,gap) for t in train];met=metrics(train,cnt)
                return (met['absolute_error']+met['stationary_false'],met['stationary_false'],met['absolute_error'],-threshold,gap)
            th,gap=min([(th,gap) for gap in [.28,.36,.44,.52] for th in thresholds],key=rank)
            params[m]={'threshold':float(th),'gap_seconds':gap}
            output[m]=[suppress(t,ss[t['name']],th,gap) for t in test]
        return output,params,{'scaler':scaler,'rf':rf,'positive_scaler':ps,'ocsvm':oc,'params':params,'warning':'Experimental. Offline symmetric filtering; weak labels; no production integration.'}
    records=[]
    for i,t in enumerate(new):
        train=[a for j,a in enumerate(new) if j!=i]+old
        cnt,params,_=train_eval(train,[t]);record=dict(name=t['name'],label=t['label'],actual=t['actual'],native=t['native'],**{m:cnt[m][0] for m in methods})
        for m in methods: record[m+'_threshold']=params[m]['threshold'];record[m+'_gap_seconds']=params[m]['gap_seconds']
        records.append(record);print(i,record,flush=True)
    df=pd.DataFrame(records);df.to_csv(out+'/trial_results.csv',index=False)
    results=pd.DataFrame([dict(model=m,**metrics(new,df[m])) for m in methods]);results.to_csv(out+'/summary.csv',index=False);print(results.to_string(index=False))
    _,params,art=train_eval(new+old,[]);joblib.dump(art,out+'/experimental_models.joblib',compress=3);print(params,flush=True)
if __name__=='__main__':run(sys.argv[1],sys.argv[2])
