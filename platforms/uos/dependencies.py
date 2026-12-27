"""Build machine only. Fetch versioned archives into a reusable, verified cache."""
import hashlib, json, os, subprocess, sys
from pathlib import Path
src=Path(__file__).resolve().parent
cache=Path(sys.argv[1])
cache.mkdir(parents=True,exist_ok=True)
def curl(url,dst):
    subprocess.run(['curl','-fsSL','--retry','3','--proto','=https','--proto-redir','=https',url,'-o',str(dst)],check=True)
def check(path,sha):
    with path.open('rb') as f:
        h=hashlib.sha256()
        for b in iter(lambda:f.read(4<<20),b''):h.update(b)
    if h.hexdigest()!=sha:raise ValueError('hash mismatch: '+str(path))
    print(path,flush=True)
def download(dst,sha,url=None,package=None):
    if not dst.exists():
        if not url:
            api=cache/(package+'.json')
            curl('https://pypi.org/pypi/'+package.replace('@','/')+'/json',api)
            url=next(i['url'] for i in json.loads(api.read_bytes())['urls'] if i['digests']['sha256']==sha)
        part=dst.with_suffix('.partial')
        curl(url,part);check(part,sha);part.replace(dst)
    check(dst,sha)
download(cache/'sdist.tar.gz','0570c9736b5e2a239b651da18687238eeba7fc2369dcdfd8cbb009dc1321e23f',package='llama-cpp-python@0.3.38')
download(cache/'node2.tar.xz','9aa8e9d2298ab68c600bd6fb86a6c13bce11a4eca1ba9b39d79fa021755d7c37','https://nodejs.org/dist/v22.22.0/node-v22.22.0-linux-x64.tar.xz')
download(cache/'py.tar.gz','482ab7e324d42b0701f9ae88a8a86e9591b84a9a89d69e91d760796474609aad','https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.12.16%2B20261215-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz')
(cache/'wheels').mkdir(exist_ok=True)
for line in (src/'wheels.sha256').read_text('utf-8').splitlines():
    sha,name=line.split()
    package,ver=name.split('-')[:2]
    download((cache if package=='ziglang' else cache/'wheels')/name,sha,package=package+'@'+ver)
