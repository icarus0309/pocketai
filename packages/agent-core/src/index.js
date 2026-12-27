import { Agent } from '@mariozechner/pi-agent-core';
import { createAssistantMessageEventStream } from '@mariozechner/pi-ai';
import { TOOL_SCHEMAS, toolInstructions, openAITools, parseAssistantResponse, toOpenAIMessages } from './protocol.js';

export { Agent };
export { TOOL_SCHEMAS, parseAssistantResponse, toOpenAIMessages, openAITools };
export const PI_VERSION = '0.73.1';

if (typeof globalThis.structuredClone !== 'function') {
  // Pi's argument validator clones JSON tool arguments. Old Android WebViews
  // need this JSON-only fallback; no native handles are passed through it.
  globalThis.structuredClone = (value) => JSON.parse(JSON.stringify(value));
}

let sequence = 0;
function requestId(prefix = 'pi') { return `${prefix}-${Date.now().toString(36)}-${++sequence}`; }
function abortedError() { const error = new Error('Operation cancelled'); error.name = 'AbortError'; return error; }

function usage() {
  return { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0,
    cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } };
}

export function createLocalAgent({ host, model = 'local-model', systemPrompt = '你是口袋 AI，一个在本机运行的助手。请使用用户的语言回答。',
  toolSchemas = TOOL_SCHEMAS, toolNames = toolSchemas.map((tool) => tool.name), maxModelCalls = 6, maxTokens = 256 } = {}) {
  if (!host?.generate || !host?.executeTool) throw new Error('A local generate/executeTool host is required');
  let modelCalls = 0;
  const schemas = toolSchemas.filter((tool) => toolNames.includes(tool.name));
  const agentTools = schemas.map((schema) => ({ ...schema, label: schema.name, executionMode: 'sequential',
    execute: async (_id, args, signal) => {
      if (signal?.aborted) throw abortedError();
      const result = await host.executeTool({ name: schema.name, args, requestId: requestId('tool'), signal });
      if (signal?.aborted) throw abortedError();
      if (result?.ok === false) throw new Error(result.error || 'Local tool failed');
      const value = result?.ok === true ? result.result : result;
      const text = typeof value === 'string' ? value : JSON.stringify(value ?? null);
      if (text.length > 131072) throw new Error('Tool result exceeds the context budget');
      return { content: [{ type: 'text', text }], details: { local: true, name: schema.name } };
    },
  }));
  const streamFn = (piModel, context, options = {}) => {
    const stream = createAssistantMessageEventStream();
    const assistant = { role: 'assistant', content: [], api: 'pocketai-local', provider: 'pocketai-local',
      model: piModel.id, usage: usage(), stopReason: 'stop', timestamp: Date.now() };
    stream.push({ type: 'start', partial: assistant });
    void (async () => {
      const id = requestId('generate');
      const cancel = () => { void host.cancel?.({ requestId: id }); };
      try {
        if (options.signal?.aborted) throw abortedError();
        if (++modelCalls > maxModelCalls) throw new Error(`本轮已达到 ${maxModelCalls} 次模型调用上限，请缩小任务后重试。`);
        options.signal?.addEventListener('abort', cancel, { once: true });
        const reply = await host.generate({
          requestId: id, model: piModel.id,
          messages: toOpenAIMessages(`${context.systemPrompt ?? systemPrompt}\n${toolInstructions(schemas)}`, context.messages),
          tools: openAITools(schemas), max_tokens: maxTokens, temperature: 0.2, signal: options.signal,
        });
        if (options.signal?.aborted) throw abortedError();
        if (reply?.ok === false) throw new Error(reply.error || 'Local generation failed');
        const parsed = parseAssistantResponse(reply?.ok === true ? reply.result : reply, id);
        assistant.content = parsed.content;
        assistant.stopReason = parsed.stopReason;
        for (let index = 0; index < assistant.content.length; index++) {
          const block = assistant.content[index];
          if (block.type === 'text') {
            stream.push({ type: 'text_start', contentIndex: index, partial: assistant });
            stream.push({ type: 'text_delta', contentIndex: index, delta: block.text, partial: assistant });
            stream.push({ type: 'text_end', contentIndex: index, content: block.text, partial: assistant });
          } else if (block.type === 'toolCall') {
            stream.push({ type: 'toolcall_start', contentIndex: index, partial: assistant });
            stream.push({ type: 'toolcall_end', contentIndex: index, toolCall: block, partial: assistant });
          }
        }
        stream.push({ type: 'done', reason: assistant.stopReason, message: assistant });
      } catch (error) {
        assistant.stopReason = options.signal?.aborted || error?.name === 'AbortError' ? 'aborted' : 'error';
        assistant.errorMessage = error?.message ?? String(error);
        stream.push({ type: 'error', reason: assistant.stopReason, error: assistant });
      } finally {
        options.signal?.removeEventListener('abort', cancel);
        stream.end(assistant);
      }
    })();
    return stream;
  };
  const agent = new Agent({ initialState: {
    systemPrompt, thinkingLevel: 'off', tools: agentTools,
    model: { id: model, name: model, api: 'pocketai-local', provider: 'pocketai-local', baseUrl: '', reasoning: false,
      input: ['text', 'image'], contextWindow: 8192, maxTokens, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } },
  }, streamFn, toolExecution: 'sequential' });
  return {
    agent,
    async run(prompt, images) { modelCalls = 0; await agent.prompt(prompt, images); return agent.state.messages; },
    abort() { agent.abort(); },
    reset() { agent.reset(); modelCalls = 0; },
    exportMessages() { return JSON.parse(JSON.stringify(agent.state.messages)); },
    restore(messages) {
      if (agent.state.isStreaming) throw new Error('Wait for the current task to finish');
      if (!Array.isArray(messages)) throw new Error('Invalid conversation');
      agent.state.messages = messages.filter((message) => ['user', 'assistant', 'toolResult'].includes(message?.role));
    },
  };
}
