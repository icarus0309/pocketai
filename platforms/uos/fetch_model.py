from pathlib import Path
import concurrent.futures,hashlib,subprocess,time,os,sys,shutil
store=Path(sys.argv[1] if len(sys.argv)>1 else 'cache')
store.mkdir(exist_ok=True,parents=True)
size=5680522464
sha='03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8'
url='https://modelscope.cn/models/unsloth/Qwen3.5-9B-GGUF/resolve/master/Qwen3.5-9B-Q4_K_M.gguf'
block=32*1024**2
def get(i):
    start=i*block
    end=min(size,start+block)-1
    part=store/f'chunk{i:04}'
    if part.exists() and part.stat().st_size==end-start+1:return part
    for attempt in range(10):
        tmp=part.with_suffix('.tmp')
        hdr=part.with_suffix('.hdr')
        res=subprocess.run(['curl','-fsSL','--connect-timeout','20','--max-time','160','--range',f'{start}-{end}','-D',str(hdr),'-o',str(tmp),url])
        if not res.returncode and tmp.stat().st_size==end-start+1 and f'content-range: bytes {start}-{end}/{size}' in hdr.read_text(errors='replace').lower():
            tmp.replace(part)
            hdr.unlink()
            return part
        time.sleep(2+attempt)
    raise RuntimeError(i)
model=store/'Qwen3.5-9B-Q4_K_M.gguf'
if model.exists():
    with model.open('rb') as f:assert hashlib.file_digest(f,'sha256').hexdigest()==sha
else:
    h=hashlib.sha256()
    begin=time.monotonic()
    with concurrent.futures.ThreadPoolExecutor(6) as pool, model.with_suffix('.tmp').open('wb') as out:
        for i,part in enumerate(pool.map(get,range((size+block-1)//block))):
            b=part.read_bytes();out.write(b);h.update(b)
            if i%5==0:print(i,round(out.tell()/size*100,1),round(out.tell()/1e6/(time.monotonic()-begin),1),'MB/s',flush=True)
    if h.hexdigest()!=sha:raise ValueError(h.hexdigest())
    model.with_suffix('.tmp').replace(model)
    for i in range((size+block-1)//block):(store/f'chunk{i:04}').unlink()
print(model,sha,flush=True)
