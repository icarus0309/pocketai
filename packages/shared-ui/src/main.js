import { createLocalAgent, PI_VERSION } from '@pocketai/agent-core';
import { installHostBridge, bridgeHost } from '@pocketai/agent-core/bridge';

const bridge = installHostBridge(window);
const host = bridgeHost(bridge);
const byId = (id) => document.getElementById(id);
const view = Object.fromEntries(['model', 'status', 'messages', 'welcome', 'input', 'send', 'workspace', 'open-chat'].map((id) => [id, byId(id)]));
const STORAGE_KEY = 'pocketai.pi.messages.v1';
let runtime;
let busy = false;
let capabilities = {};
let assistantBody;

window.PocketAIAgent = { createLocalAgent, PI_VERSION, get runtime() { return runtime; }, bridge };
function status(text) { view.status.textContent = text; }
function scrollBottom() { window.scrollTo({ top: document.documentElement.scrollHeight, behavior: 'smooth' }); }
function bubble(role, text, error = false) {
  view.welcome.hidden = true;
  const box = document.createElement('article');
  box.className = `message ${role}${error ? ' error' : ''}`;
  const label = document.createElement('div'); label.className = 'role';
  label.textContent = role === 'user' ? '你' : role === 'tool' ? '本地工具' : '口袋 AI';
  const body = document.createElement('div'); body.className = 'body'; body.textContent = text;
  box.append(label, body); view.messages.append(box); scrollBottom(); return body;
}
function toolEvent(event) {
  const box = document.createElement('article'); box.className = 'message tool';
  const details = document.createElement('details');
  const summary = document.createElement('summary'); summary.textContent = `${event.toolName} · ${event.type === 'tool_execution_start' ? '执行中' : event.isError ? '失败' : '完成'}`;
  const pre = document.createElement('pre'); pre.textContent = JSON.stringify(event.type === 'tool_execution_start' ? event.args : event.result, null, 2);
  details.append(summary, pre); box.append(details); view.messages.append(box); view.welcome.hidden = true; scrollBottom();
}
function setBusy(value) { busy = value; view.input.disabled = value; view.model.disabled = value; view.send.textContent = value ? '停止' : '发送'; }
function persist() {
  try {
    const messages = runtime.exportMessages();
    const saved = JSON.stringify({ model: view.model.value, messages });
    if (saved.length < 2000000) localStorage.setItem(STORAGE_KEY, saved);
  } catch { /* Private WebViews may disable localStorage; inference still works. */ }
}
function setupRuntime(model, restore = false) {
  runtime = createLocalAgent({ host, model: model || 'local-model', toolNames: capabilities.tools?.map((tool) => typeof tool === 'string' ? tool : tool.name) });
  runtime.agent.subscribe((event) => {
    if (event.type === 'agent_start') status('Pi 正在本机执行任务…');
    if (event.type === 'message_start' && event.message.role === 'assistant') assistantBody = null;
    if (event.type === 'message_update' && event.assistantMessageEvent.type === 'text_delta') {
      const text = event.assistantMessageEvent.delta;
      if (text) { assistantBody ??= bubble('assistant', ''); assistantBody.textContent += text; scrollBottom(); }
    }
    if (event.type === 'tool_execution_start' || event.type === 'tool_execution_end') toolEvent(event);
    if (event.type === 'message_end' && event.message.role === 'assistant' && event.message.errorMessage) {
      bubble('assistant', event.message.errorMessage, true);
    }
    if (event.type === 'agent_end') { persist(); status('任务完成 · 对话与工具在本机运行'); }
  });
  if (restore) {
    try {
      const saved = JSON.parse(localStorage.getItem(STORAGE_KEY) || 'null');
      if (saved?.model === model && Array.isArray(saved.messages)) {
        runtime.restore(saved.messages);
        for (const message of saved.messages) {
          if (message.role === 'user') {
            const parts = Array.isArray(message.content) ? message.content : [];
            const text = typeof message.content === 'string' ? message.content
              : parts.filter((part) => part?.type === 'text' && typeof part.text === 'string').map((part) => part.text).join('\n');
            const image = parts.some((part) => part?.type === 'image') ? '[图片附件]' : '';
            bubble('user', [text, image].filter(Boolean).join('\n'));
          }
          if (message.role === 'assistant') {
            const text = message.content.filter((part) => part.type === 'text').map((part) => part.text).join('\n');
            if (text) bubble('assistant', text);
          }
        }
      }
    } catch { /* Corrupt UI cache is ignored, never executed. */ }
  }
}
async function refresh() {
  if (busy) return;
  status('正在检查本地模型…');
  try {
    capabilities = await bridge.request('capabilities', {});
    if (capabilities?.ok === true && capabilities.result) capabilities = capabilities.result;
    view.workspace.textContent = capabilities.workspace || '本地沙箱工作区';
    view.model.replaceChildren();
    const installed = capabilities.models?.filter((item) => item.installed) || [];
    const choices = installed.length ? installed : [{ id: capabilities.model || 'local-model', name: capabilities.model || '本地模型' }];
    for (const model of choices) { const option = document.createElement('option'); option.value = model.id; option.textContent = model.name || model.id; view.model.append(option); }
    if (capabilities.model && choices.some((item) => item.id === capabilities.model)) view.model.value = capabilities.model;
    view['open-chat'].hidden = !['android', 'harmony', 'ios'].includes(capabilities.platform) || capabilities.openChat === false;
    view.messages.replaceChildren();
    view.welcome.hidden = false;
    setupRuntime(view.model.value, true);
    status(capabilities.ready === false ? '本地模型尚未准备好，请先在原生聊天页下载模型。' : `${capabilities.platform || 'local'} · Pi ${PI_VERSION} · 本地模型已连接`);
  } catch (error) { status(`本地连接失败：${error.message}`); setupRuntime('local-model'); }
}
byId('composer').addEventListener('submit', async (event) => {
  event.preventDefault();
  if (busy) { runtime?.abort(); status('正在停止本地推理…'); return; }
  const prompt = view.input.value.trim(); if (!prompt) return;
  if (prompt.length > 8000) { status('消息过长，请缩短到 8000 字符以内。'); return; }
  view.input.value = ''; bubble('user', prompt); setBusy(true);
  try { await runtime.run(prompt); }
  catch (error) { bubble('assistant', error.message, true); }
  finally { setBusy(false); persist(); }
});
byId('new-chat').addEventListener('click', () => {
  if (busy) return;
  runtime?.reset(); view.messages.replaceChildren(); view.welcome.hidden = false;
  try { localStorage.removeItem(STORAGE_KEY); } catch { /* optional UI persistence */ }
  status('已开始新对话');
});
byId('refresh').addEventListener('click', refresh);
view.model.addEventListener('change', () => { view.messages.replaceChildren(); view.welcome.hidden = false; setupRuntime(view.model.value); status('已切换模型并开始新对话'); });
view['open-chat'].addEventListener('click', () => bridge.request('openChat', {}).catch((error) => status(error.message)));
byId('example').addEventListener('click', () => { view.input.value = '请列出工作区中的文件。'; view.input.focus(); });
view.input.addEventListener('keydown', (event) => { if (event.key === 'Enter' && (event.ctrlKey || event.metaKey)) { event.preventDefault(); byId('composer').requestSubmit(); } });
void refresh();
