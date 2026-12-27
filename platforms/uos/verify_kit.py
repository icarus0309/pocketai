"""Verify every file, joined model and launch script. Write/cross-check a portable checksum list."""
from pathlib import Path
import hashlib,sys,tarfile
sys.stdout.reconfigure(encoding='utf-8')
p=Path(sys.argv[1])
digest=hashlib.sha256()
lines=[]
for name in ['start.sh','app.tar.gz','model.part1','model.part2','model.part3','使用说明.txt','示例/01-东区.csv','示例/02-南区.csv']:
    f=p/name
    assert 0<f.stat().st_size<4294967296,name
    h=hashlib.sha256()
    with f.open('rb') as stream:
        for b in iter(lambda:stream.read(4<<20),b''):
            h.update(b)
            if name.startswith('model.part'):digest.update(b)
    if name=='app.tar.gz':
        assert 'hash='+h.hexdigest() in (p/'start.sh').read_text('utf-8')
        with tarfile.open(f) as arc:
            names={n.name:n for n in arc.getmembers()}
            for file in ['app.mjs','ui.js','run.sh','sheets.py','index.html','test_sheets.py','style.css','python/bin/python3.12','bin/llama-server','bin/node']:
                assert './'+file in names,file
            for file in ['python/bin/python3.12','bin/node','bin/llama-server']:
                assert names['./'+file].mode & 0o100
            assert not any(n.startswith('/') or '..' in n.split('/') for n in names)
    lines.append(h.hexdigest()+'  '+name+'\n')
    print(lines[-1],end='',flush=True)
assert digest.hexdigest()=='03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8'
manifest=p/'SHA256SUMS'
data=''.join(lines).encode('utf-8')
if '--write' in sys.argv:manifest.write_bytes(data)
assert manifest.read_bytes()==data
print('KIT_OK',sum(f.stat().st_size for f in p.rglob('*') if f.is_file()))
