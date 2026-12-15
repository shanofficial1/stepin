import zipfile,json,sys,hashlib,glob
import numpy as np,pandas as pd
from collections import Counter
from pathlib import Path
def audit(root,out):
    result=[]
    with zipfile.ZipFile(root+'/way-walking-dataset.zip') as z:
        for n in z.namelist():
            data=z.read(n); rows=[json.loads(l) for l in data.splitlines()]; m=rows[0]
            o=[r['orientation'] for r in rows[1:] if r.get('sensor')=='rotationVector' and 'orientation' in r]
            events=Counter(r['sensor'] for r in rows[1:] if r.get('type')=='sample')
            counts=[r['values'][0] for r in rows[1:] if r.get('sensor')=='stepCounter']
            ts={}
            for r in rows[1:]:
                if r.get('type')=='sample':ts.setdefault(r['sensor'],[]).append(r['timestampNanos'])
            rates={k:(len(set(v))-1)/((max(v)-min(v))/1e9) for k,v in ts.items() if len(set(v))>1}
            assert len(rows)-1==m['sampleCount']
            assert all(v==m['sensors'][k]['sampleCount'] for k,v in events.items())
            result.append(dict(filename=n,sha256=hashlib.sha256(data).hexdigest(),activity=m['activityLabel'],participant=m['participantId'],device=m['device']['model'],hand=m['hand'],actual_steps=m['actualSteps'],footfalls=len(m['footfallOffsetsMs']),duration_s=m['durationNanos']/1e9,requested_hz=m['requestedRateHz'],accel_hz=rates['accelerometer'],gyro_hz=rates['gyroscope'],total_events=len(rows)-1,step_detector_events=events['stepDetector'],counter_delta=counts[-1]-counts[0] if len(counts) else None,nominal_inclination=m['intendedInclinationDegrees'],inclination_p05=np.quantile([r['inclinationDegrees'] for r in o],.05),inclination_median=np.median([r['inclinationDegrees'] for r in o]),inclination_p95=np.quantile([r['inclinationDegrees'] for r in o],.95),outside_roll_fraction=np.mean([r['outsideRoll'] is True for r in o]),ambiguous_roll_fraction=np.mean([r['rollState']!='measured' for r in o])))
    pd.DataFrame(result).to_csv(out,index=False)
    print(pd.DataFrame(result)[['activity','duration_s','actual_steps','step_detector_events','inclination_median','outside_roll_fraction']].to_string(index=False))
if __name__=='__main__':audit(sys.argv[1],sys.argv[2])
