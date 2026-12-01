// Keep the published Pi loop, EventStream and validators unchanged. Local hosts
// supply inference, so browser bundles do not register unrelated cloud SDKs.
export { EventStream, AssistantMessageEventStream, createAssistantMessageEventStream }
  from '../../../node_modules/@mariozechner/pi-ai/dist/utils/event-stream.js';
export { validateToolArguments, validateToolCall }
  from '../../../node_modules/@mariozechner/pi-ai/dist/utils/validation.js';
export { parseStreamingJson }
  from '../../../node_modules/@mariozechner/pi-ai/dist/utils/json-parse.js';

export function streamSimple() {
  throw new Error('PocketAI requires its local-host StreamFn; cloud providers are not bundled.');
}
