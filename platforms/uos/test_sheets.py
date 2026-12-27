from pathlib import Path
import tempfile,hashlib,sys,unittest,os
from openpyxl import Workbook,load_workbook
from sheets import main
class Test(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        self.files=[]
        self.original={}
        for i,rs in enumerate([
            [('001','东区',520000.20),('002','西区',390000),('006','东区',500000)],
            [('001','东区',780000),('003','南区',600000.10),('004','东区',560000.05)]]):
            self.files.append(self.add('样表'+str(i)+'.xlsx',[('客户编号','支行','余额')]+rs))
    def add(self,name,rows):
        p=self.root/name
        wb=Workbook()
        for row in rows:wb.active.append(row)
        wb.save(p)
        self.original[p]=hashlib.sha256(p.read_bytes()).digest()
        return dict(path=str(p),name=name)
    def tearDown(self):
        for p,h in self.original.items():self.assertEqual(hashlib.sha256(p.read_bytes()).digest(),h)
    def runplan(self,files,**plan):
        output=self.root/'out.xlsx'
        r=main(dict(task='run',plan=plan,files=files,output=str(output)))
        self.assertTrue(r['checked'])
        wb=load_workbook(output);self.addCleanup(wb.close)
        self.assertEqual(wb.sheetnames,['汇总','明细','处理说明'])
        return wb,r
    def test_pipeline(self):
        w,r=self.runplan(self.files,action='process',dedup=['客户编号'],filters=[dict(column='余额',op='gt',value='500000')],group=['支行'],sums=['余额'])
        self.assertEqual(r['stats']['输出'],3)
        self.assertEqual(r['stats']['去重排除'],1)
        self.assertEqual(r['stats']['筛选排除'],2)
        self.assertEqual(w['汇总']['C4'].value,1680000.35)
        self.assertEqual(w['明细']['A2'].value,'001')
        self.assertEqual(w['明细']['F4'].value,4)
        self.assertEqual(w['汇总']['C2'].value,1080000.25)
    def test_compare(self):
        w,r=self.runplan(self.files,action='compare',left='客户编号',right='客户编号',leftValue='余额',rightValue='余额')
        self.assertEqual(r['stats']['金额不符'],1)
        self.assertEqual(w['明细']['E2'].value,-259999.8)
        self.assertEqual(w['明细'].max_row,6)
    def test_duplicate(self):
        with self.assertRaisesRegex(ValueError,'重复'):self.runplan(self.files,action='compare',left='支行',right='支行')
    def test_lookup(self):
        w,r=self.runplan(self.files,action='lookup',left='客户编号',right='客户编号')
        self.assertEqual(w['明细'].max_row,4)
    def test_formula(self):
        with self.assertRaisesRegex(ValueError,'公式'):self.runplan([self.add('公式.xlsx',[['ID'],['=2+2']])],action='process')
    def test_csv(self):
        p=self.root/'中文.csv'
        p.write_text("编号,姓名\n0001,=1+1\n0002,\n",encoding='gb18030')
        w,r=self.runplan([dict(path=str(p),name=p.name)],action='process')
        self.assertEqual(w['明细']['B2'].data_type,'s')
        self.assertEqual(w['明细']['A2'].value,'0001')
    def test_empty(self):
        w,r=self.runplan(self.files,action='process',filters=[dict(column='余额',op='gt',value='900000')])
        self.assertEqual(w['汇总']['A2'].value,0)
    def test_invalid(self):
        with self.assertRaisesRegex(ValueError,'列名'):self.runplan(self.files,action='process',sums=['金额'])
if __name__=='__main__':unittest.main()
