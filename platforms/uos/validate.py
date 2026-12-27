"""Run against the loopback server started with the shipped model and a fresh user home."""
import urllib.request as web, urllib.error, json,time,sys,re,io,os
from openpyxl import load_workbook,Workbook
url='http://127.0.0.1:'+os.getenv('POCKET_PORT','17840')+'/'
opener=web.build_opener(web.ProxyHandler({}))
def get(endpoint):return opener.open(url+endpoint,timeout=60).read()
def call(endpoint,body={}):
    data=body if isinstance(body,bytes) else json.dumps(body).encode()
    req=web.Request(url+endpoint,data,{'X-Pocket':key})
    try:return json.load(opener.open(req,timeout=80))
    except urllib.error.HTTPError as e:raise RuntimeError(e.read().decode()) from e
for t in range(90):
    try:
        index=get('').decode()
        break
    except OSError:time.sleep(1)
else:raise RuntimeError('UI unreachable')
key=re.search('name="session" content="([^"]+)"',index).group(1)
print('UI',len(get('ui.js')),len(get('style.css')),flush=True)
files=[]
for i,rs in enumerate([
    [('001','东区',520000.20),('002','西区',390000),('006','东区',500000)],
    [('001','东区',780000),('003','南区',600000.10),('004','东区',560000.05)]]):
    wb=Workbook()
    for row in [('客户编号','支行','余额')]+rs:wb.active.append(row)
    buf=io.BytesIO();wb.save(buf)
    f=call('upload?name=test'+str(i)+'.xlsx',buf.getvalue())
    assert f['columns']==['客户编号','支行','余额']
    files.append(f['id'])
def task(payload):
    t=time.monotonic();j=call('run',payload);last=''
    for i in range(1250):
        r=call('job',j)
        if last!=r['step']:
            last=r['step'];print(round(time.monotonic()-t,1),last,flush=True)
        if r['done']:
            print(round(time.monotonic()-t,1),r,flush=True)
            assert not r.get('failure')
            return r['value']
        time.sleep(1)
    raise RuntimeError('timeout')
def verify(r):
    assert r['result']['checked']
    wb=load_workbook(io.BytesIO(get('download/'+r['result']['download'])))
    assert wb['汇总']['C4'].value==1680000.35
    assert wb['明细'].max_row==4 and wb['明细']['A2'].value=='001'
    assert wb['明细']['F4'].value==4
    wb.close()
verify(task(dict(ids=files,manual=dict(action='process',dedup=['客户编号'],filters=[dict(column='余额',op='gt',value='500000')],group=['支行'],sums=['余额']))))
for i in range(360):
    h=call('status')
    if h['health']=='已就绪':break
    if h['health']=='未启动':raise RuntimeError(h)
    time.sleep(1)
else:raise RuntimeError('engine timeout')
print(h,flush=True)
r=task(dict(ids=files,prompt='合并两张表，按客户编号去重保留第一条，筛选余额大于50万元的记录，按支行统计记录数和余额合计。'))
assert r['pi']=='0.73.1' and ['tool_execution_end','excel',False] in r['traces']
verify(r)
if '--full' in sys.argv:
    r=task(dict(ids=files,prompt='请按客户编号对账，对比两张表的余额，列出单边记录和差额。'))
    assert r['result']['stats']['金额不符']==1 and r['result']['stats']['输出']==5
    r=task(dict(ids=[],prompt='只用数字回答，12加25等于多少？'))
    assert '37' in r['answer']
print('POCKETAI_UOS_PASS',flush=True)
