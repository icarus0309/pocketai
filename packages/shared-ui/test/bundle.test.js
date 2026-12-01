import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { installHostBridge } from '../../agent-core/src/bridge.js';

test('Android Promise bridge resolves native JSON without touching the network', async () => {
  const calls = [];
  const scope = { PocketAndroid: { postMessage(value) { calls.push(JSON.parse(value)); } } };
  const bridge = installHostBridge(scope);
  const pending = bridge.request('capabilities', {});
  scope.PocketAIBridge.resolve(calls[0].id, { result: { platform: 'android' } });
  assert.deepEqual(await pending, { platform: 'android' });
});

test('built browser artifact contains genuine Pi loop and no cloud provider registration', async () => {
  const meta = JSON.parse(await readFile(new URL('../dist/bundle-meta.json', import.meta.url), 'utf8'));
  const names = Object.keys(meta.inputs).map((name) => name.replaceAll('\\', '/'));
  assert.ok(names.some((name) => name.includes('@mariozechner/pi-agent-core/dist/agent-loop.js')));
  assert.ok(!names.some((name) => name.includes('register-builtins.js')));
  const js = await readFile(new URL('../dist/pocketai.js', import.meta.url), 'utf8');
  assert.ok(!/https:\/\/(?:api\.openai\.com|api\.anthropic\.com)/.test(js));
  const html = await readFile(new URL('../dist/index.html', import.meta.url), 'utf8');
  assert.ok(!/<script[^>]+src=["']https?:/.test(html));
  assert.ok(fileURLToPath(new URL('../dist/pocketai.js', import.meta.url)));
  new vm.Script(js); // Browser bundle is syntactically valid without Node imports.
});

test('browser bundle runs Pi tool loop without process, require or cloud SDKs (host fixture)', async () => {
  class Element {
    value = '';
    textContent = '';
    hidden = false;
    children = [];
    append(...children) { this.children.push(...children); }
    replaceChildren(...children) { this.children = children; }
    addEventListener() {}
    focus() {}
  }
  const elements = new Map();
  const scope = {
    console, setTimeout, clearTimeout, AbortController, TextEncoder, TextDecoder, URL, URLSearchParams,
    document: {
      getElementById(id) { if (!elements.has(id)) elements.set(id, new Element()); return elements.get(id); },
      createElement() { return new Element(); }, documentElement: { scrollHeight: 0 },
    },
    localStorage: { getItem() { return null; }, setItem() {}, removeItem() {} },
    scrollTo() {},
    PocketAIHost: { async request(method) {
      if (method === 'capabilities') return { model: 'unit-fixture', platform: 'unit-fixture', ready: true };
      throw new Error('Unexpected UI bridge request');
    } },
  };
  scope.window = scope;
  const context = vm.createContext(scope);
  const js = await readFile(new URL('../dist/pocketai.js', import.meta.url), 'utf8');
  vm.runInContext(js, context);
  assert.equal(vm.runInContext('typeof process', context), 'undefined');
  assert.equal(vm.runInContext('typeof require', context), 'undefined');
  let calls = 0;
  const runtime = scope.PocketAIAgent.createLocalAgent({ host: {
    async generate(request) {
      if (++calls === 1) return { text: '<tool_call>{"name":"list_files","arguments":{"path":"."}}</tool_call>' };
      assert.equal(request.messages.at(-1).role, 'tool');
      assert.match(request.messages.at(-1).content, /fixture.txt/);
      return { text: '找到 fixture.txt' };
    },
    async executeTool(request) { assert.equal(request.name, 'list_files'); return { ok: true, result: ['fixture.txt'] }; },
  } });
  await runtime.run('列出文件');
  assert.equal(calls, 2);
  assert.equal(runtime.agent.state.messages.at(-1).stopReason, 'stop', JSON.stringify(runtime.exportMessages()));
  assert.match(runtime.agent.state.messages.at(-1).content[0].text, /fixture.txt/);
});
