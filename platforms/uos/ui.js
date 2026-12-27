'use strict';
const $=id=>document.getElementById(id);
const token=document.querySelector('[name=session]').content;
let files=[],manual=false,active='',history=[],loading=false,online=false;
const pause=ms=>new Promise(r=>setTimeout(r,ms));
const show=e=>{$('error').textContent=e?.message||String(e||'')};
function el(tag,txt='',cls=''){const e=document.createElement(tag);e.className=cls;e.textContent=txt;return e}
async function request(path,data={},binary=false){
  const res=await fetch('/'+path,{method:'POST',headers:{'X-Pocket':token},body:binary?data:JSON.stringify(data)});
  const v=await res.json();if(v.error)throw new Error(v.error);return v;
}
async function state(){
  try{const r=await request('status');online=r.health==='已就绪';
    $('status').className=online?'ok':'';$('status').textContent=r.health==='启动中'?'正在加载 Qwen3.5-9B…':r.status;}
  catch{online=false;$('status').className='';$('status').textContent='本地服务已断开，请重新启动。'}
  buttons();
}
function buttons(){
  $('send').disabled=loading||(!active&&(manual?!files.length:!online));
  $('send').textContent=active?'停止':manual?'执行规则':'发送　↑';
  for(const id of ['new','mode','add','action'])$(id).disabled=!!active||loading;
  document.querySelectorAll('.file button,.file input,.file select,#fields select,#fields input').forEach(e=>e.disabled=!!active||loading);
}
function options(values,initial=''){
  const s=el('select');for(const opt of values){const [v,t]=Array.isArray(opt)?opt:[opt,opt];s.add(new Option(t,v))}
  if(initial!==undefined&&initial!=='')s.value=String(initial);return s;
}
function fields(){
  const target=$('fields');target.replaceChildren();if(!manual)return;
  const cols=i=>[['','不选'],...(files[i]?.columns||[])];
  function field(key,label,opts){
    const l=el('label',label),input=opts?options(opts):el('input');input.id=key;l.append(input);target.append(l);
  }
  if($('action').value==='process'){
    field('dedup','先去重',cols(0));field('column','筛选列',cols(0));
    field('op','条件',[['gt','大于'],['ge','大于等于'],['lt','小于'],['le','小于等于'],['eq','等于'],['ne','不等于'],['contains','包含'],['empty','为空'],['filled','非空']]);
    field('value','筛选值');field('group','分组',cols(0));field('sums','求和',cols(0));
    $('hint').textContent='按添加顺序合并同表头文件。去重保留首条，随后筛选，最后统计。全部留空只合并。';
  }else{
    field('left','左表键',cols(0));field('right','右表键',cols(1));field('leftValue','左表金额（可选）',cols(0));field('rightValue','右表金额（可选）',cols(1));
    $('hint').textContent='依次添加左表和右表。关联键应唯一且非空。选择双方金额列可计算差额。';
  }
}
function plan(){
  const v=k=>$(k).value, arr=k=>v(k)?[v(k)]:[];
  const action=v('action');
  return action==='process'?{action,dedup:arr('dedup'),filters:v('column')?[{column:v('column'),op:v('op'),value:v('value')}]:[],group:arr('group'),sums:arr('sums')}:
    {action,left:v('left'),right:v('right'),leftValue:v('leftValue'),rightValue:v('rightValue')};
}
function repaint(){
  $('count').textContent=files.length;const host=$('files');host.replaceChildren();
  files.forEach((f,i)=>{
    const card=el('div','','file'),del=el('button','×');del.title='移除表格';
    del.onclick=async()=>{try{await request('remove',{id:f.id});files.splice(i,1);history=[];repaint();show('')}catch(e){show(e)}};
    const controls=el('div'),sheet=options(f.sheets.map((v,k)=>[String(k),v]),f.sheet),header=el('input');
    header.type='number';header.min=1;header.max=100;header.value=f.header;header.title='表头行号';
    const edit=async()=>{try{loading=true;buttons();files[i]=await request('edit',{id:f.id,sheet:Number(sheet.value),header:Number(header.value)});history=[];show('')}
      catch(e){show(e)}finally{loading=false;repaint()}};
    sheet.onchange=edit;header.onchange=edit;controls.append(sheet,el('span','表头'),header);
    card.append(del,el('b',(i+1)+' · '+f.name),controls,el('small',f.columns.join(' / ')||f.warning));host.append(card);
  });
  fields();buttons();
}
async function add(list){
  if(loading||active)return;show('');loading=true;buttons();history=[];
  try{for(const file of list){
    if(file.size>64*1024*1024)throw new Error('单文件限 64 MB，请分批。');
    $('step').textContent='读取表头…';
    files.push(await request('upload?name='+encodeURIComponent(file.name),file,true));
  }}catch(e){show(e)}finally{loading=false;$('step').textContent='';$('add').value='';repaint()}
}
$('add').onchange=e=>add([...e.target.files]);
$('drop').onkeydown=e=>{if(e.key==='Enter')$('add').click()};
for(const type of ['dragenter','dragover','dragleave','drop'])document.addEventListener(type,e=>{
  e.preventDefault();$('drop').classList.toggle('hover',type==='dragenter'||type==='dragover');
  if(type==='drop')add([...e.dataTransfer.files]);
});
$('action').onchange=fields;
function mode(value){manual=value;$('manual').hidden=!manual;$('prompt').hidden=manual;$('mode').textContent=manual?'返回 AI 模式':'规则模式';fields();buttons()}
$('mode').onclick=()=>mode(!manual);
document.querySelectorAll('[data-example]').forEach(e=>e.onclick=()=>{mode(false);$('prompt').value=e.dataset.example;$('prompt').focus();if(!files.length)show('请先从左侧添加需要处理的表格。')});
function post(role,msg,result){
  $('welcome').hidden=true;
  const card=el('article',msg,role==='user'?'user':'ai');$('chat').append(card);
  if(result){const a=el('a','↓  下载结果表　'+result.name);a.href='/download/'+result.download;a.download=result.name;card.append(a);
    card.append(el('small','已回读校验 · 同时保存在主目录 PocketAI/结果'))}
  $('scroll').scrollTop=$('scroll').scrollHeight;
}
async function send(){
  if(loading)return;
  if(active){await request('cancel',{id:active}).catch(show);return}
  show('');const prompt=$('prompt').value.trim();
  if(!manual&&!prompt)return;
  const spec=manual?plan():null;loading=true;buttons();
  try{
    const r=await request('run',{ids:files.map(f=>f.id),prompt,history:history.slice(-4),manual:spec});
    active=r.id;loading=false;buttons();post('user',manual?'按所选规则处理 '+files.length+' 份表格':prompt);
    if(!manual)$('prompt').value='';
    const start=Date.now();
    for(;;){
      const job=await request('job',{id:active});
      $('step').textContent=job.step+' · '+Math.round((Date.now()-start)/1000)+' 秒';
      if(job.done){
        if(job.failure)throw new Error(job.failure);
        const {answer,result}=job.value;post('assistant',answer,result);
        if(!manual)history.push({role:'user',content:prompt},{role:'assistant',content:answer});
        break;
      }
      await pause(750);
    }
  }catch(e){show(e);if(!manual&&!$('prompt').value)$('prompt').value=prompt}
  finally{loading=false;active='';$('step').textContent='';buttons()}
}
$('send').onclick=send;
$('prompt').onkeydown=e=>{if(!e.isComposing&&e.key==='Enter'&&!e.shiftKey){e.preventDefault();if(!active&&!$('send').disabled)send()}};
$('new').onclick=async()=>{if(active||loading)return;try{
  loading=true;buttons();for(const f of files)await request('remove',{id:f.id});
  history=[];files=[];document.querySelectorAll('article').forEach(x=>x.remove());$('welcome').hidden=false;
  $('prompt').value='';show('');mode(false)
}catch(e){show(e)}finally{loading=false;repaint()}};
$('exit').onclick=async()=>{if(confirm('退出口袋 AI 并释放模型内存？未完成的任务将停止。')){await request('stop').catch(()=>{});document.body.replaceChildren(el('article','口袋 AI 已退出，可以关闭此页面。'))}};
buttons();state();setInterval(state,3500);
