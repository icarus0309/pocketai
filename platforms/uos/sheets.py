"""PocketAI offline workbook tool. Receives paths only from the host, never from the model."""
import sys, os, re, json, decimal, csv, zipfile, itertools, datetime, tempfile
from pathlib import Path
from collections import Counter
from decimal import Decimal
from contextlib import contextmanager, ExitStack
from openpyxl import load_workbook, Workbook
from openpyxl.cell import WriteOnlyCell
from openpyxl.styles import Font, PatternFill, Alignment
from openpyxl.utils import get_column_letter
from openpyxl.worksheet.dimensions import ColumnDimension
from openpyxl.utils.exceptions import InvalidFileException
decimal.getcontext().prec=60
LIMIT=500000
def check(ok,why):
    if not ok: raise ValueError(why)
def text(v):
    if v is None:return ''
    if isinstance(v,datetime.datetime) and v.time()==datetime.time():return v.date().isoformat()
    if isinstance(v,float) and v.is_integer():return str(int(v))
    return str(v).strip()
def numeric(v):
    s=text(v).replace('，',',').replace('￥','').replace('¥','').strip()
    if not s:return None
    if isinstance(v,float) and abs(v)<1e20: return Decimal(str(v))
    if not re.fullmatch(r'[+-]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?%?',s) or len(s)>40:
        raise ValueError('发现非数值内容，请检查筛选或求和列。')
    return Decimal(s.replace(',','').rstrip('%'))/(100 if s.endswith('%') else 1)
def amount(x):return format(x,'f')
def decode(path):
    for code in ('utf-8-sig','gb18030'):
        try:
            with open(path,encoding=code) as f:
                while f.read(65536): pass
            return code
        except UnicodeDecodeError:pass
    raise ValueError('CSV 编码无法识别，请另存为 UTF-8 CSV。')
def row_xls(s,b):
    import xlrd
    for i in range(s.nrows):
        out=[]
        for c in s.row(i):
            if c.ctype==xlrd.XL_CELL_DATE:out.append(xlrd.xldate_as_datetime(c.value,b.datemode))
            elif c.ctype==xlrd.XL_CELL_ERROR:raise ValueError(f'旧表第 {i+1} 行含错误值。')
            else:out.append(c.value)
        yield out
def row_xlsx(s):
    if s.max_column:check(s.max_column<=512,'表格超过 512 列，请移除多余空白列。')
    s.reset_dimensions()
    for i,row in enumerate(s.iter_rows(),1):
        out=[]
        for c in row:
            if c.data_type=='f':raise ValueError(f'第 {i} 行包含公式。请先用 WPS 重算并另存为纯值副本。')
            if c.data_type=='e':raise ValueError(f'第 {i} 行含错误值，请先检查源表。')
            v=c.value
            if isinstance(v,(int,float)) and re.fullmatch('0{2,32}',c.number_format or '') and int(v)==v:
                v=str(int(v)).zfill(len(c.number_format))
            out.append(v)
        yield out
@contextmanager
def table(f):
    path=Path(f['path'])
    ext=path.suffix.lower()
    idx=f.get('sheet',0)
    header=f.get('header',1)
    check(type(header)==int and 1<=header<=100,'表头行号需在 1 至 100 之间。')
    with ExitStack() as stack:
        if ext=='.csv':
            names=['CSV']
            fp=stack.enter_context(open(path,encoding=decode(path),newline=''))
            sample=fp.read(8192);fp.seek(0)
            try:dialect=csv.Sniffer().sniff(sample,delimiters=',\t;')
            except csv.Error:dialect=csv.excel
            rows=csv.reader(fp,dialect)
        elif ext=='.xlsx':
            with zipfile.ZipFile(path) as z:
                check(len(z.infolist())<=5000 and sum(i.file_size for i in z.infolist())<512*1024**2,'解压后的表格过大，请拆分。')
            b=load_workbook(path,read_only=True,data_only=False,keep_links=False)
            stack.callback(b.close)
            sheets=[s for s in b.worksheets if s.sheet_state=='visible']
            names=[s.title for s in sheets]
            check(type(idx)==int and 0<=idx<len(names),'找不到所选工作表。')
            rows=row_xlsx(sheets[idx])
        elif ext=='.xls':
            import xlrd
            b=xlrd.open_workbook(path,on_demand=True);stack.callback(b.release_resources)
            names=[s.name for s in b.sheets() if s.visibility==0]
            check(type(idx)==int and 0<=idx<len(names),'找不到所选工作表。')
            rows=row_xls(b.sheet_by_name(names[idx]),b)
        else: raise ValueError('仅接受 xlsx、xls、csv 表格。')
        check(0<=idx<len(names),'工作表不存在。')
        raw=list(next(itertools.islice(rows,header-1,None),[]))
        while raw and not text(raw[-1]):raw.pop()
        cols=list(map(text,raw))
        check(0<len(cols)<=512,'未找到有效表头，或列数超过 512。请调整表头行号。')
        check(all(cols) and len(set(cols))==len(cols),'表头中存在空白或重名列，请调整表头行号或修正源表。')
        check(all(len(x)<=120 for x in cols),'存在过长列名，请检查表头行号。')
        def records():
            for n,row in enumerate(rows,header+1):
                check(n<=LIMIT+100,'单表超过 50 万行，请拆分。')
                if not any(text(x) for x in row):continue
                check(not any(text(x) for x in row[len(cols):]),f'第 {n} 行存在无列名的数据。')
                yield n,dict(zip(cols,list(row)+[None]*max(0,len(cols)-len(row))))
        yield dict(columns=cols,sheets=names,name=names[idx]),records()

def inspect(f):
    try:
        with table(f) as (info,_):return info
    except Exception as e:
        # Keep sheet selection available even when the first row is a report title.
        if Path(f['path']).suffix.lower()=='.xlsx' and isinstance(e,ValueError) and '表头' in str(e):
            b=load_workbook(f['path'],read_only=True,keep_links=False)
            try:return dict(columns=[],sheets=[s.title for s in b.worksheets if s.sheet_state=='visible'],warning=str(e))
            finally:b.close()
        raise

def cell(ws,v,head=False):
    if isinstance(v,Decimal):
        if len(v.as_tuple().digits)>15:v=amount(v)
    if isinstance(v,int) and len(str(abs(v)))>15:v=str(v)
    if isinstance(v,str):check(len(v)<=32767,'单元格超过 Excel 的字符上限。')
    c=WriteOnlyCell(ws,value=v)
    if isinstance(v,str):c.data_type='s'
    if head:
        c.font=Font(name='Microsoft YaHei',bold=True,color='FFFFFF',size=10)
        c.fill=PatternFill('solid',fgColor='11665C')
        c.alignment=Alignment(vertical='center')
    elif isinstance(v,Decimal):
        c.number_format='#,##0.00##########;[Red](#,##0.00##########);0.00'
    return c
def newtab(w,title,cols):
    s=w.create_sheet(title,index=0 if title=='汇总' else None);s.freeze_panes='A2';s.sheet_view.showGridLines=False
    s.row_dimensions[1].height=25
    for i,v in enumerate(cols,1):
        s.column_dimensions[get_column_letter(i)].width=max(18,min(48,len(v)*2+6)) if title!='处理说明' else [22,85][i-1]
    s.append([cell(s,h,True) for h in cols])
    def add(vals):s.append([cell(s,x) for x in vals])
    return s,add
def checkcol(c,cols):
    check(isinstance(c,str) and c in cols,'没有这个列名：'+str(c)[:120])
    return c
def matches(row,condition):
    c,op,val=condition['column'],condition['op'],condition['value']
    a=text(row[c]);b=text(val)
    if op=='empty':return not a
    if op=='filled':return bool(a)
    if op=='contains':return b in a
    if op=='eq':return a==b
    if op=='ne':return a!=b
    if not a:return False
    if re.fullmatch(r'\d{4}-\d\d-\d\d',b):
        left,right=datetime.date.fromisoformat(a[:10]),datetime.date.fromisoformat(b)
    else:left,right=numeric(row[c]),numeric(b)
    return {'gt':left>right,'ge':left>=right,'lt':left<right,'le':left<=right}[op]

def execute(req):
    wb=Workbook(write_only=True)
    try:
        return compute(req,wb)
    finally:
        for sheet in wb.worksheets:
            if not sheet.closed:sheet.close()
        wb.close()
def compute(req,wb):
    plan=req['plan'];files=req['files']
    check(0<len(files)<=20,'请选 1 至 20 份表格。')
    op=plan['action']
    check(op in ['process','compare','lookup'],'操作类型无效。')
    metas=[inspect(f) for f in files]
    cols=metas[0]['columns']
    check(all(m['columns'] for m in metas),'请确认所有表头正确。')
    stats=Counter();warnings=[];groups={};seen=set()
    out=Path(req['output']);check(not out.exists(),'输出已存在。')
    def populate_summary(head,body):
        sheet,put=newtab(wb,'汇总',head)
        for r in body:put(r)
    if op=='process':
        check(all(set(m['columns'])==set(cols) for m in metas),'纵向合并需要各表列名相同，列顺序可以不同。')
        unique=plan.get('dedup',[]);group=plan.get('group',[]);totals=plan.get('sums',[]);filters=plan.get('filters',[])
        for arr in [unique,group,totals]:
            check(type(arr)==list and len(arr)<=12 and len(set(arr))==len(arr),'列名重复或超过 12 个。')
            for col in arr:checkcol(col,cols)
        check(type(filters)==list and len(filters)<=8,'最多可使用 8 个同时满足的筛选条件。')
        for q in filters:
            checkcol(q['column'],cols)
            check(q['op'] in ['empty','filled','contains','eq','ne','gt','ge','lt','le'] and isinstance(q.get('value'),str),'筛选条件无效。')
            if q['op'] not in ['empty','filled']:check(text(q['value']),'请填写筛选值。')
        _,add=newtab(wb,'明细',cols+['来源文件','来源工作表','原行号'])
        for f in files:
            with table(f) as (info,rows):
                for n,r in rows:
                    stats['读取']+=1
                    check(stats['读取']<=LIMIT,'超过 50 万行，请分批。')
                    if unique:
                        key=tuple(text(r[c]) for c in unique)
                        if not all(key):stats['空键保留']+=1
                        elif key in seen:stats['去重排除']+=1;continue
                        else:seen.add(key)
                    try:
                        if not all(matches(r,q) for q in filters):stats['筛选排除']+=1;continue
                        vals=[numeric(r[c]) for c in totals]
                    except (ValueError,TypeError) as e:
                        raise ValueError(f"{f['name']} 第 {n} 行数值或日期格式有误，请复核。") from e
                    stats['空金额']+=vals.count(None)
                    key=tuple(text(r[c]) for c in group)
                    state=groups.setdefault(key,[0]+[Decimal(0)]*len(totals))
                    state[0]+=1
                    for j,v in enumerate(vals,1):
                        if v is not None:state[j]+=v
                    add([r[c] for c in cols]+[f['name'],info['name'],n])
                    stats['输出']+=1
        check(stats['读取']==stats['输出']+stats['去重排除']+stats['筛选排除'],'校验未通过。')
        check(stats['输出']==sum(v[0] for v in groups.values()),'分组行数不一致。')
        total=[sum((s[j+1] for s in groups.values()),Decimal(0)) for j in range(len(totals))]
        def body():
            for k,v in sorted(groups.items()):yield [x or '（空白）' for x in k]+v
            if group:yield ['合计']+['']*(len(group)-1)+[stats['输出']]+total
            elif not groups:yield [0]+total
        populate_summary(group+['记录数']+[c+'合计' for c in totals],body())
        summary=f"读取 {stats['读取']} 行，去重排除 {stats['去重排除']} 行，筛选排除 {stats['筛选排除']} 行，保留 {stats['输出']} 行。"
        if group:summary+=f"共 {len(groups)} 组。"
        if totals:summary+='\n'+'，'.join(c+'合计 '+amount(v) for c,v in zip(totals,total))+'。'
        if stats['空键保留']:warnings.append(f"去重键为空的 {stats['空键保留']} 条记录单独保留。")
        if stats['空金额']:warnings.append(f"求和时跳过了 {stats['空金额']} 个空值。")
        ops={'empty':'为空','filled':'非空','contains':'包含','eq':'等于','ne':'不等于','gt':'>','ge':'≥','lt':'<','le':'≤'}
        rules=['按上传顺序纵向合并，忽略全空行。']
        if unique:rules.append('先按 '+'、'.join(unique)+' 去重，保留首次出现。')
        if filters:rules.append('筛选（同时满足） '+' 且 '.join(q['column']+' '+ops[q['op']]+' '+q['value'] for q in filters))
        if group:rules.append('分组 '+'、'.join(group))
        if totals:rules.append('求和 '+'、'.join(totals))
        expected={'明细':stats['输出']+1,'汇总':(len(groups)+2 if group else 2)}
    else:
        check(len(files)==2,'对账或关联需要正好两张表。')
        right=metas[1]['columns']
        lk=checkcol(plan['left'],cols);rk=checkcol(plan['right'],right)
        lv=plan.get('leftValue','');rv=plan.get('rightValue','')
        check(bool(lv)==bool(rv),'请同时指定双方金额列，或均留空。')
        if lv:checkcol(lv,cols);checkcol(rv,right)
        db=[]
        for ix,f in enumerate(files):
            d={}
            with table(f) as (info,rows):
                for n,r in rows:
                    k=text(r[[lk,rk][ix]])
                    check(k and k not in d,f"第 {ix+1} 张表第 {n} 行的关联键为空或重复。请先清洗后再做一对一关联。")
                    d[k]=(n,r);stats['读取']+=1
                    check(stats['读取']<=LIMIT,'对账超过 50 万行。')
            db.append(d)
        _,add=newtab(wb,'明细',['匹配状态','关联键','左表行','右表行']+(['差额（左减右）'] if lv else [])+['左·'+x for x in cols]+['右·'+x for x in right])
        for k in dict.fromkeys(itertools.chain(*db)):
            a,x=db[0].get(k,(None,{}));b,y=db[1].get(k,(None,{}))
            if op=='lookup' and not a:continue
            status='仅右表' if not a else '仅左表' if not b else '匹配'
            delta=None
            if lv and a and b:
                v1,v2=numeric(x[lv]),numeric(y[rv])
                if v1 is None or v2 is None:status='金额缺失'
                else:
                    delta=v1-v2
                    if delta:status='金额不符'
            stats[status]+=1;stats['输出']+=1
            add([status,k,a,b]+([delta] if lv else [])+[x.get(c) for c in cols]+[y.get(c) for c in right])
        tally=[[s,stats[s]] for s in ['匹配','仅左表','仅右表','金额不符','金额缺失'] if stats[s]]
        populate_summary(['状态','记录数'],tally+[['合计',stats['输出']]])
        check(sum(v for _,v in tally)==stats['输出'],'对账记录数不一致。')
        expected={'明细':stats['输出']+1,'汇总':len(tally)+2}
        summary=f"读取 {stats['读取']} 行，输出 {stats['输出']} 行。"+'，'.join(f'{s} {v} 行' for s,v in tally)
        rules=[('双表全量对账' if op=='compare' else '按左表关联')+f'，关联键 {lk} / {rk}。']
        if lv:rules.append(f'差额 = 左表 {lv} − 右表 {rv}')
    if any(f['path'].endswith('.xls') for f in files):warnings.append('旧版 XLS 读取保存时的缓存值，请先在 WPS 中复核。')
    _,put=newtab(wb,'处理说明',['项目','内容'])
    put(['计算结果',summary])
    for f,m in zip(files,metas):put(['来源',f"{f['name']} · {m['name']} · 第 {f.get('header',1)} 行表头"])
    for line in rules:put(['执行规则',line])
    for line in warnings:put(['注意',line])
    put(['记录口径','按非空数据行计数。明细保留原行号。输出为新表，不保留原格式或宏。'])
    wb.save(out)
    verify=load_workbook(out,read_only=True,keep_links=False)
    try:
        for title,count in expected.items():
            check(sum(1 for _ in verify[title].rows)==count,'输出回读行数不一致。')
    finally:verify.close()
    return dict(summary=summary,stats=dict(stats),rules=rules,warnings=warnings,checked=True)
def main(req):
    if req['task']=='inspect':return inspect(req['file'])
    if req['task']=='run':return execute(req)
    raise ValueError('未知请求。')
if __name__=='__main__':
    try:reply={'ok':True,'result':main(json.load(sys.stdin))}
    except (ValueError,KeyError,TypeError,ArithmeticError,csv.Error) as e:reply={'ok':False,'error':str(e)[:250]}
    except Exception as e:reply={'ok':False,'error':'文件无法处理，请检查格式、保护状态、磁盘空间与表头。('+type(e).__name__+')'}
    print(json.dumps(reply,ensure_ascii=True))
