import {build} from 'esbuild';
import {fileURLToPath} from 'node:url';
import {dirname,resolve} from 'node:path';
import {mkdir,copyFile,writeFile,readFile} from 'node:fs/promises';
const root=dirname(fileURLToPath(import.meta.url)),dest=resolve(process.argv[2]||'dist-uos');
await mkdir(dest,{recursive:true});
const result=await build({entryPoints:[resolve(root,'server.mjs')],outfile:resolve(dest,'app.mjs'),platform:'node',bundle:true,target:'node22',format:'esm',metafile:true,
  banner:{js:"import {createRequire as __req} from 'node:module'; const require=__req(import.meta.url);"},
  plugins:[{name:'offline',setup(b){b.onResolve({filter:/^@mariozechner\/pi-ai$/},()=>({path:resolve(root,'../../packages/agent-core/src/browser-pi-ai.js')}))}}]});
const inputs=Object.keys(result.metafile.inputs);
if(!inputs.some(x=>x.endsWith('pi-agent-core/dist/agent-loop.js'))||inputs.some(x=>/node_modules\/(openai|@aws-sdk|@anthropic-ai)/.test(x)))throw new Error('Pi bundle check failed');
for(const f of ['index.html','ui.js','style.css','sheets.py','test_sheets.py','run.sh'])await copyFile(resolve(root,f),resolve(dest,f));
await mkdir(resolve(dest,'licenses'),{recursive:true});
const names=new Set(inputs.map(s=>s.split('node_modules/').pop()).map(s=>s.startsWith('@')?s.split('/').slice(0,2).join('/'):s.split('/')[0]));
const {readdir}=await import('node:fs/promises');
for(const name of names){
  if(name==='..'||!name)continue;
  const d=resolve(root,'../../node_modules',name);
  for(const f of await readdir(d).catch(()=>[]))if(/^license(\..*)?$/i.test(f))await copyFile(resolve(d,f),resolve(dest,'licenses',name.replace('/','-')+'-license.txt'));
}
await copyFile(resolve(root,'../windows/licenses/Qwen3.5-2B-LICENSE.txt'),resolve(dest,'licenses/Apache-2.0.txt'));
await copyFile(resolve(root,'../../LICENSE'),resolve(dest,'licenses/PocketAI.txt'));
await writeFile(resolve(dest,'licenses/notice.txt'),'PocketAI UOS 0.1.0\nQwen3.5-9B (Qwen team) Apache-2.0, quantization by Unsloth Q4_K_M\nhttps://huggingface.co/unsloth/Qwen3.5-9B-GGUF\nhttps://huggingface.co/Qwen/Qwen3.5-9B\nllama.cpp distributed in llama-cpp-python 0.3.38 source\nPi Agent 0.73.1\n'+[...names].join('\n'));
console.log('Pi Agent offline bundle built');
