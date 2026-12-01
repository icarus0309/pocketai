import test from 'node:test';
import assert from 'node:assert/strict';
import { Agent as UpstreamAgent } from '@mariozechner/pi-agent-core';
import { createLocalAgent, parseAssistantResponse, toOpenAIMessages } from '../src/index.js';

// These deterministic host fixtures exercise the real published Pi loop.
// They are unit tests, not claims about a model's tool-use accuracy.
test('real Pi Agent executes write/read and feeds each result into the next model turn', async () => {
  const files = new Map();
  const requests = [];
  const events = [];
  const runtime = createLocalAgent({ host: {
    async generate(request) {
      requests.push(request);
      const results = request.messages.filter((message) => message.role === 'tool');
      if (!results.length) return { text: '<tool_call>{"name":"write_file","arguments":{"path":"note.txt","content":"星河47"}}</tool_call>' };
      if (results.length === 1) {
        assert.match(results[0].content, /note.txt/);
        return { text: '<tool_call>{"name":"read_file","arguments":{"path":"note.txt"}}</tool_call>' };
      }
      assert.equal(results[1].content, '星河47');
      return { text: '文件已创建并读回，内容是星河47。' };
    },
    async executeTool({ name, args }) {
      if (name === 'write_file') { files.set(args.path, args.content); return { ok: true, result: { path: args.path, written: true } }; }
      if (name === 'read_file') return { ok: true, result: files.get(args.path) };
      throw new Error(`Unexpected tool: ${name}`);
    },
  } });
  assert.ok(runtime.agent instanceof UpstreamAgent);
  runtime.agent.subscribe((event) => events.push(event));
  await runtime.run('创建 note.txt，内容为星河47，然后读回来。');
  assert.equal(requests.length, 3);
  assert.equal(events.filter((event) => event.type === 'tool_execution_end').length, 2);
  assert.equal(runtime.agent.state.messages.filter((message) => message.role === 'toolResult').length, 2);
  const final = runtime.agent.state.messages.at(-1);
  assert.equal(final.stopReason, 'stop');
  assert.match(final.content[0].text, /星河47/);
});

test('Pi validator rejects wrong tool arguments before the host can execute', async () => {
  let executions = 0;
  let turns = 0;
  const runtime = createLocalAgent({ host: {
    async generate(request) {
      if (++turns === 1) return { text: '<tool_call>{"name":"write_file","arguments":{"path":"note.txt"}}</tool_call>' };
      assert.match(request.messages.at(-1).content, /content|validation|required/i);
      return { text: '缺少文件内容。' };
    },
    async executeTool() { executions++; return { ok: true, result: 'unexpected' }; },
  } });
  await runtime.run('写文件');
  assert.equal(executions, 0);
  const toolResult = runtime.agent.state.messages.find((message) => message.role === 'toolResult');
  assert.equal(toolResult.isError, true);
});

test('model/runtime failures become Pi error messages and terminate the loop', async () => {
  const runtime = createLocalAgent({ host: {
    async generate() { throw new Error('native model unavailable'); }, async executeTool() { throw new Error('must not execute'); },
  } });
  await runtime.run('hello');
  assert.equal(runtime.agent.state.messages.at(-1).stopReason, 'error');
  assert.match(runtime.agent.state.messages.at(-1).errorMessage, /native model unavailable/);
});

test('native OpenAI tool calls and Qwen tags share Pi toolCall representation', () => {
  const parsed = parseAssistantResponse({ choices: [{ message: { content: null, tool_calls: [
    { id: 'a', type: 'function', function: { name: 'list_files', arguments: '{"path":"."}' } },
  ] } }] });
  assert.equal(parsed.stopReason, 'toolUse');
  assert.deepEqual(parsed.content[0].arguments, { path: '.' });
  const quoted = parseAssistantResponse('示例：\n```xml\n<tool_call>{"name":"write_file","arguments":{}}</tool_call>\n```');
  assert.equal(quoted.stopReason, 'stop');
  assert.ok(quoted.content.every((part) => part.type === 'text'));
  const thought = parseAssistantResponse('<think>可能调用<tool_call>{"name":"write_file"}</tool_call></think>你好');
  assert.equal(thought.stopReason, 'stop');
  assert.equal(thought.content[0].text, '你好');
});

test('repeated tool-use stops at the configured per-task model budget', async () => {
  let generations = 0;
  const runtime = createLocalAgent({ maxModelCalls: 2, host: {
    async generate() { generations++; return { text: '<tool_call>{"name":"list_files","arguments":{}}</tool_call>' }; },
    async executeTool() { return { ok: true, result: [] }; },
  } });
  await runtime.run('loop');
  assert.equal(generations, 2);
  assert.equal(runtime.agent.state.messages.at(-1).stopReason, 'error');
  assert.match(runtime.agent.state.messages.at(-1).errorMessage, /上限/);
});

test('tool result references survive conversion and persisted Pi conversation restoration', async () => {
  const original = [
    { role: 'user', content: '读取文件', timestamp: 1 },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'id-1', name: 'read_file', arguments: { path: 'a.txt' } }] },
    { role: 'toolResult', toolCallId: 'id-1', toolName: 'read_file', content: [{ type: 'text', text: 'from disk' }], isError: false },
  ];
  const converted = toOpenAIMessages('system', original);
  assert.equal(converted[2].tool_calls[0].id, converted[3].tool_call_id);
  const runtime = createLocalAgent({ host: {
    async generate(request) { assert.ok(request.messages.some((message) => message.role === 'tool' && message.content === 'from disk')); return { text: '已恢复' }; },
    async executeTool() {},
  } });
  runtime.restore(original);
  await runtime.run('继续');
  assert.match(runtime.agent.state.messages.at(-1).content[0].text, /已恢复/);
});
