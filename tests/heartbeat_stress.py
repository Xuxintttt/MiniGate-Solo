"""Bounded APFS stress test using only a fresh temporary directory."""
import collections,json,os,runpy,tempfile,time
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
P=runpy.run_path(str(Path(__file__).resolve().parents[1]/'mac'/'policy.py'))
def main(rounds=75000):
    if not hasattr(os,'O_NOFOLLOW') or not hasattr(os,'getuid'):raise SystemExit('Run on macOS')
    counts=collections.Counter()
    with tempfile.TemporaryDirectory() as tmp:
        path=Path(tmp)/'snapshot';new=Path(tmp)/'next'
        def write():
            data=dict(stamp=[time.time(),time.clock_gettime(time.CLOCK_MONOTONIC)],pid=os.getpid())
            with os.fdopen(os.open(new,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),'wb') as f:f.write(json.dumps(data).encode())
            os.replace(new,path)
        def run():
            for _ in range(rounds):write()
        write()
        uid=os.getuid()
        with ThreadPoolExecutor(max_workers=1) as executor:
            job=executor.submit(run)
            while not job.done():
                counts['reads']+=1
                if not P['trusted'](path,uid=uid):counts['legacy_rejected']+=1
                record=P['guard_health'](path,uid)
                if not record or not P['continuous'](*record['stamp'],4.5):counts['current_rejected']+=1
            job.result()
    print('writes',rounds,'reads',counts['reads'],'legacy rejected',counts['legacy_rejected'],'current rejected',counts['current_rejected'])
    if not counts['reads'] or counts['current_rejected']:raise SystemExit('Check file replacement and system sleep events')
if __name__=='__main__':main()
