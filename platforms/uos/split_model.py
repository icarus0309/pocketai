from pathlib import Path
import sys,hashlib
source=Path(sys.argv[1])
kit=Path(sys.argv[2])
kit.mkdir(parents=True,exist_ok=True)
assert source.stat().st_size==5680522464
hash=hashlib.sha256()
with source.open('rb') as f:
    for i,bytes in enumerate([2000000000,2000000000,1680522464],1):
        p=kit/f'model.part{i}'
        with p.with_suffix('.partial').open('wb') as out:
            while bytes:
                b=f.read(min(8388608,bytes))
                if not b:raise ValueError('incomplete file')
                hash.update(b);out.write(b);bytes-=len(b)
        p.with_suffix('.partial').replace(p)
        print(p,flush=True)
if hash.hexdigest()!='03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8':raise ValueError('wrong model digest')
