import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createLocalAgent } from '../../../packages/agent-core/src/index.js';

const base = process.env.POCKETAI_BASE_URL ?? 'http://127.0.0.1:17840';
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(base)) throw new Error('Tests only target a loopback PocketAI host.');
const trace = { startedUtc: new Date().toISOString(), base, generations: [], tools: [], events: [] };
const output = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../data/tests/windows-e2e.json');
async function saveTrace() { await fs.mkdir(path.dirname(output), { recursive: true }); await fs.writeFile(output, JSON.stringify(trace, null, 2)); }
async function post(route, data) {
  const response = await fetch(`${base}${route}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data) });
  const result = await response.json();
  if (!response.ok) throw new Error(`HTTP ${response.status}: ${JSON.stringify(result)}`);
  return result;
}
const status = await fetch(`${base}/api/status`).then(r => r.json());
assert.equal(status.ready, true); assert.equal(status.platform, 'windows');
trace.status = status;
const started = performance.now();
const textReply = await post('/api/generate', { requestId: `smoke-chat-${Date.now()}`, messages: [{ role: 'user', content: '请只回答一句话：本地推理成功。' }], max_tokens: 48, temperature: 0 });
assert.ok(textReply.choices?.[0]?.message?.content?.trim(), 'real model must generate text');
trace.chat = { elapsedMs: Math.round(performance.now() - started), result: textReply };
assert.equal((await post('/api/tools/execute', { name: 'write_file', args: { path: 'agent-input.txt', content: '项目：口袋 AI\n目标：离线本地代理\n平台：Windows\n' } })).ok, true);
const agent = createLocalAgent({ model: 'pocketai-local', maxTokens: 256, maxModelCalls: 6, host: {
  async generate(data) {
    const time = performance.now(); const response = await post('/api/generate', data);
    trace.generations.push({ elapsedMs: Math.round(performance.now() - time), response });
    await saveTrace();
    return response;
  },
  async executeTool(data) {
    const response = await post('/api/tools/execute', data);
    trace.tools.push({ name: data.name, args: data.args, response });
    await saveTrace();
    return response;
  },
  cancel(data) { return post('/api/cancel', data); }
} });
agent.agent.subscribe(event => { if (['tool_execution_start', 'tool_execution_end', 'agent_end'].includes(event.type)) trace.events.push({ type: event.type, name: event.toolName, isError: event.isError }); });
await agent.run('请实际使用 read_file 读取 agent-input.txt，随后使用 write_file 创建 agent-result.txt，用一行写出项目与目标，最后说明你写入了哪个文件。不要仅给出示例。');
trace.messages = agent.exportMessages();
assert.ok(trace.tools.some(t => t.name === 'read_file' && t.response.ok), 'Pi must execute a real read tool');
assert.ok(trace.tools.some(t => t.name === 'write_file' && t.response.ok), 'Pi must execute a real write tool');
const written = await post('/api/tools/execute', { name: 'read_file', args: { path: 'agent-result.txt' } });
assert.equal(written.ok, true); assert.match(written.result.content, /口袋/); assert.match(written.result.content, /离线/);
assert.equal((await post('/api/tools/execute', { name: 'read_file', args: { path: '../escape.txt' } })).ok, false);
const denied = await fetch(`${base}/api/tools/execute`, { method: 'POST', headers: { 'Content-Type': 'application/json', Origin: 'https://example.com' }, body: JSON.stringify({ name: 'list_files', args: {} }) });
assert.equal(denied.status, 403);
trace.finishedUtc = new Date().toISOString(); trace.result = 'passed';
await saveTrace();
console.log(JSON.stringify({ result: trace.result, chatElapsedMs: trace.chat.elapsedMs, modelCalls: trace.generations.length, tools: trace.tools.map(t => t.name), output }, null, 2));
