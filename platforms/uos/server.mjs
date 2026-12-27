import http from 'node:http';
import fs from 'node:fs';
import {promises as f} from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import os from 'node:os';
import {randomBytes} from 'node:crypto';
import {spawn} from 'node:child_process';
import {runAgent} from './agent.mjs';

process.umask(0o077);
const app=path.dirname(fileURLToPath(import.meta.url));
const root=process.env.POCKETAI_HOME||path.join(os.homedir(),'PocketAI');
const out=path.join(root,'结果');
const model=path.join(root,'models','model.gguf');
const id=()=>randomBytes(16).toString('hex');
const api=id(),key=id(),addr='127.0.0.1';
await f.mkdir(out,{recursive:true});
const tmp=await f.mkdtemp(path.join(root,'.session-'));
const saved=new Map(),reports=new Map(),tasks=new Map();
let busy=null,engine=null,enginePort,shutting=false,health='启动中',status='正在准备本地模型';
const clean={HOME:os.homedir(),LANG:'C.UTF-8',LC_ALL:'C.UTF-8',PATH:'/usr/bin:/bin',TMPDIR:tmp,LD_LIBRARY_PATH:path.join(app,'lib'),OPENBLAS_NUM_THREADS:'1',OMP_NUM_THREADS:'1',HF_HUB_OFFLINE:'1'};
const wait=ms=>new Promise(r=>setTimeout(r,ms));
function check(x,why){if(!x)throw new Error(why)}
function engineCall(endpoint,data,signal){
  return new Promise((ok,fail)=>{
    const payload=data&&Buffer.from(JSON.stringify(data));
    const req=http.request({host:addr,port:enginePort,path:endpoint,signal,method:payload?'POST':'GET',headers:{Authorization:'Bearer '+key,...(payload?{'Content-Type':'application/json','Content-Length':payload.length}:{})}},res=>{
      const all=[];res.on('data',v=>all.push(v));res.on('error',fail);res.on('end',()=>{
        try{const parsed=JSON.parse(Buffer.concat(all).toString());
          if(res.statusCode!==200)return fail(new Error(String(parsed.error?.message||'本地推理引擎尚未就绪').slice(0,200)));
          ok(parsed)}catch{fail(new Error('推理引擎响应异常'))}
      });
    });
    req.on('error',fail);req.setTimeout(data?1200000:2500,()=>req.destroy(new Error('推理响应超时')));
    req.end(payload);
  });
}
async function boot(){
  const probe=http.createServer();
  await new Promise((r,j)=>{probe.on('error',j);probe.listen(0,addr,r)});
  enginePort=probe.address().port;await new Promise(r=>probe.close(r));
  const secret=path.join(tmp,'key');await f.writeFile(secret,key+'\n');
  const log=fs.openSync(path.join(root,'engine.log'),'w',0o600);
  if(shutting)return;
  const args=['-m',model,'--host',addr,'--port',String(enginePort),'--api-key-file',secret,'--offline','--no-webui','--no-warmup','-ngl','0','-c','8192','-np','1','-t','6','-tb','8','-b','512','-ub','256','--load-mode','none','--log-disable'];
  engine=spawn(path.join(app,'bin','llama-server'),args,{env:clean,stdio:['ignore',log,log],cwd:tmp});
  fs.closeSync(log);
  const failed=msg=>{health='未启动';status=msg+'，可使用规则模式。请查看终端和 engine.log。';console.error(status)};
  engine.on('error',e=>failed('模型启动失败 '+e.code));
  engine.on('exit',(c,s)=>{if(!shutting)failed('推理进程退出 '+(s||c))});
  while(!shutting&&health==='启动中'){
    try{const r=await engineCall('/health');if(r.status==='ok'){health='已就绪';status='Qwen3.5-9B · 本机 CPU';console.log(status);return}}catch{}
    await wait(800);
  }
}
async function generate(msg,schema,signal){
  check(health==='已就绪',status);
  const prompt=msg.map(m=>'<|im_start|>'+m.role+'\n'+m.content+'<|im_end|>\n').join('')+'<|im_start|>assistant\n<think>\n\n</think>\n\n';
  const reply=await engineCall('/completion',{prompt,n_predict:schema?400:768,temperature:0,cache_prompt:true,stream:false,stop:['<|im_end|>','<|im_start|>'],...(schema?{json_schema:schema}:{})},signal);
  check(!reply.truncated,'表头或对话较长，请新建任务或缩短要求。');
  check(!reply.stopped_limit&&reply.stop_type!=='limit','回答超过输出上限，请缩小问题范围。');
  return reply.content.trim();
}
function python(payload,signal){
  return new Promise((resolve,reject)=>{
    const proc=spawn(path.join(app,'python','bin','python3'),['-I','-B','-X','utf8',path.join(app,'sheets.py')],{cwd:tmp,env:clean,signal,timeout:1200000});
    const chunks=[];proc.stdout.on('data',x=>chunks.push(x));proc.stderr.resume();proc.stdin.on('error',()=>{});
    proc.on('error',reject);proc.on('close',code=>{
      if(code!==0)return reject(new Error('表格引擎异常退出或处理超时。'));
      let obj;try{obj=JSON.parse(Buffer.concat(chunks).toString())}catch{return reject(new Error('无法读取处理结果。'))}
      if(!obj.ok)return reject(new Error(obj.error));resolve(obj.result);
    });
    proc.stdin.end(JSON.stringify(payload));
  });
}
async function describe(file){
  const info=await python({task:'inspect',file});
  const result={...file,...info,title:info.name,name:file.name};
  saved.set(file.id,result);
  const {path:local,...pub}=result;return pub;
}
async function run(job,body){
  const signal=job.abort.signal;
  const files=(body.ids||[]).map(k=>saved.get(k));
  check(files.length<=20&&files.every(i=>i&&i.columns?.length),'请检查文件和表头。');
  const execute=async(plan,sig)=>{
    const code=id(),name='口袋AI_'+new Date().toISOString().replace(/[-:TZ.]/g,'').slice(0,14)+'_'+code.slice(0,5)+'.xlsx';
    const target=path.join(out,name),output=path.join(tmp,code+'.xlsx');
    const data=await python({task:'run',files,plan,output},sig);
    if(sig?.aborted)throw new Error('已停止');
    await f.rename(output,target);reports.set(code,{path:target,name});
    return {...data,download:code,name};
  };
  if(body.manual){
    job.step='按指定规则处理并回读校验';
    const result=await execute(body.manual,signal);
    return {answer:[result.summary,...result.rules,...result.warnings].join('\n'),result,plan:body.manual};
  }
  check(typeof body.prompt==='string'&&body.prompt.trim()&&body.prompt.length<=1500,'请输入 1 至 1500 字的要求。');
  const history=Array.isArray(body.history)?body.history.filter(x=>['assistant','user'].includes(x?.role)&&typeof x.content==='string'):[];
  return runAgent({prompt:body.prompt,files,history,generate,execute,signal,onStep:s=>{job.step=s}});
}
async function read(req,limit){
  const chunks=[];let len=0;
  for await (const c of req){len+=c.length;check(len<=limit,'文件或请求过大。');chunks.push(c)}
  return Buffer.concat(chunks);
}
const ui=http.createServer(async(req,res)=>{
  const reply=(obj,code=200)=>{res.writeHead(code,{'Content-Type':'application/json; charset=utf-8'});res.end(JSON.stringify(obj))};
  try{
    res.setHeader('Cache-Control','no-store');res.setHeader('X-Content-Type-Options','nosniff');
    res.setHeader('Referrer-Policy','no-referrer');
    res.setHeader('Content-Security-Policy',"default-src 'self'; connect-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'");
    if(req.headers.host!==addr+':'+ui.address().port||req.headers.origin&&req.headers.origin!=='http://'+req.headers.host)return reply({error:'来源不符'},403);
    const u=new URL(req.url,'http://'+req.headers.host);
    if(req.method==='GET'&&['/','/style.css','/ui.js'].includes(req.url)){
      const page=req.url==='/';let html=await f.readFile(path.join(app,page?'index.html':req.url.slice(1)),'utf8');
      if(page)html=html.replace('__SESSION_KEY__',api);
      res.setHeader('Content-Type',(page?'text/html':req.url==='/ui.js'?'text/javascript':'text/css')+'; charset=utf-8');
      res.end(html);return;
    }
    if(req.method==='GET'&&u.pathname.startsWith('/download/')){
      const info=reports.get(u.pathname.split('/')[2]);check(info,'文件不在本次会话。');
      res.setHeader('Content-Type','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      res.setHeader('Content-Disposition',"attachment; filename*=UTF-8''"+encodeURIComponent(info.name));
      fs.createReadStream(info.path).on('error',()=>res.destroy()).pipe(res);return;
    }
    if(req.method!=='POST'||req.headers['x-pocket']!==api)return reply({error:'请刷新页面。'},403);
    if(req.url==='/status')return reply({health,status,busy});
    if(req.url==='/stop'){reply({ok:true});setTimeout(close,100);return}
    if(u.pathname==='/upload'){
      check(!busy&&saved.size<20,'任务运行中或已达 20 个文件。');
      const name=u.searchParams.get('name')||'';check(/^[^/\\\x00-\x1f]{1,180}\.(xlsx|xls|csv)$/i.test(name),'请选择 XLSX、XLS 或 CSV 文件。');
      const bytes=await read(req,64*1024**2);
      const code=id(),file={id:code,name,path:path.join(tmp,code+path.extname(name).toLowerCase()),sheet:0,header:Number(u.searchParams.get('header')||1)};
      await f.writeFile(file.path,bytes,{flag:'wx'});
      try{return reply(await describe(file))}catch(e){await f.unlink(file.path);throw e}
    }
    const body=JSON.parse((await read(req,256*1024)).toString()||'{}');
    if(req.url==='/edit'||req.url==='/remove'){
      const file=saved.get(body.id);check(file&&!busy,'文件不存在或任务正在执行。');
      if(req.url==='/remove'){await f.unlink(file.path);saved.delete(body.id);return reply({ok:true})}
      return reply(await describe({...file,header:body.header,sheet:body.sheet}));
    }
    if(req.url==='/job'){
      const j=tasks.get(body.id);check(j,'找不到任务。');const {abort,...pub}=j;return reply(pub);
    }
    if(req.url==='/cancel'){if(busy===body.id)tasks.get(busy)?.abort.abort();return reply({ok:true})}
    if(req.url==='/run'){
      check(!busy,'本机正在处理其他任务。');
      const job={id:id(),abort:new AbortController(),step:'准备中',done:false};
      busy=job.id;tasks.set(job.id,job);if(tasks.size>64)tasks.delete(tasks.keys().next().value);
      void run(job,body).then(v=>job.value=v).catch(e=>job.failure=job.abort.signal.aborted?'已停止':e.message).finally(()=>{job.done=true;busy=null});
      return reply({id:job.id});
    }
    reply({error:'不存在的请求'},404);
  }catch(e){reply({error:e.message||'处理失败'},400)}
});
async function close(){
  if(shutting)return;
  shutting=true;ui.close();tasks.get(busy)?.abort.abort();
  engine?.kill('SIGTERM');
  for(let i=0;i<30&&engine?.exitCode===null&&engine?.signalCode===null;i++)await wait(100);
  if(engine?.exitCode===null&&engine?.signalCode===null)engine.kill('SIGKILL');
  await f.rm(tmp,{recursive:true,force:true});process.exit(0);
}
for(const s of ['SIGINT','SIGTERM','SIGHUP'])process.on(s,close);
ui.on('error',e=>{console.error('无法监听本地端口，请检查是否已经启动。',e.code);process.exitCode=1;f.rmSync(tmp,{recursive:true,force:true})});
ui.listen(Number(process.env.POCKET_PORT||17840),addr,()=>{
  const url='http://'+addr+':'+ui.address().port+'/';
  console.log('口袋 AI  '+url+'\n请保留当前终端，按 Ctrl+C 退出。');
  if(process.env.DISPLAY||process.env.WAYLAND_DISPLAY) {
    const browser=spawn('xdg-open',[url],{stdio:'ignore',detached:true});browser.on('error',()=>{});browser.unref();
  }
  boot().catch(e=>{health='未启动';status=e.message});
});
