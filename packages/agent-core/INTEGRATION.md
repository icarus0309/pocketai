# Shared Pi Agent integration

PocketAI uses the published `@mariozechner/pi-agent-core@0.73.1` Agent and its
unmodified loop. It is not a recreated agent loop. The custom StreamFn delegates
one inference request to the local host, then converts OpenAI tool calls or Qwen
`<tool_call>` output into Pi toolCall blocks. Pi validates arguments, invokes
tools, appends toolResult messages and initiates the next inference request.

The upstream repository's current main branch has renamed packages to
`@earendil-works/*`. This implementation intentionally pins the published
`@mariozechner` 0.73.1 APIs and checks those artifacts, rather than assuming main
and npm have identical APIs.

## Browser bridge

`window.PocketAIHost.request(method, payload) -> Promise<JSON>`:

- `capabilities`, `{}` -> `{platform, model, ready, workspace, tools, models?}`.
- `generate`, `{requestId, model, messages, tools, max_tokens, temperature}` ->
  `{text: string}` or OpenAI chat-completions `{choices:[{message:{content,
  tool_calls?}}]}`. This is **one** model inference, never a host-side agent loop.
- `executeTool`, `{requestId, name, args}` -> `{ok:true,result:any}` or
  `{ok:false,error:string}`. The host enforces the workspace sandbox and UTF-8
  byte limits. The shared UI cannot enforce native filesystem security.
- `cancel`, `{requestId}` -> cancellation acknowledgement. Cooperative local
  model cancellation may wait for a decoder callback.
- Optional `openChat`, `{}` opens the platform's existing multimodal UI.

OpenAI-format message history contains `assistant.tool_calls` and `role:"tool"`
with `tool_call_id`. MNN hosts should serialize tool calls into Qwen
`<tool_call>{"name":"...","arguments":{...}}</tool_call>` strings and tool
results into `<tool_response>...</tool_response>` user messages, while retaining
the complete role history for that **single** inference. Never drop tool results.

The default workspace tools are strictly:

- `list_files({path?:string})`: omitted path means `.`; no recursive option.
- `read_file({path:string})`: required nonempty relative path.
- `write_file({path:string,content:string})`: create/replace a UTF-8 text file.

All schemas have `additionalProperties:false`. The text schema limits content
to 65,536 characters; hosts additionally restrict actual UTF-8 bytes to 64 KiB,
canonicalize paths and reject escapes/symlinks outside the workspace. Tool names
are application-defined; the upstream Pi Agent does not require `read`/`write`.

## Native transports

The shared bundle creates the bridge when the host has not supplied one:

- Android: `window.PocketAndroid.postMessage(JSON.stringify({id,method,payload}))`.
- ArkWeb: `window.PocketHarmony.postMessage` with the same JSON string.
- WKWebView: `window.webkit.messageHandlers.pocketai.postMessage({id,method,payload})`.

Respond with JavaScript:

```js
window.PocketAIBridge.resolve(id, {result: value});
window.PocketAIBridge.resolve(id, {error: 'A readable error'});
```

The id is a string. JSON-string envelopes are also accepted. Quote values using
the platform's JSON serializer, never interpolate model text into JavaScript.

Without a native bridge, the browser uses same-origin HTTP `/api/status`,
`/api/generate`, `/api/tools/execute`, `/api/cancel` for a loopback-only desktop
host. The execute route receives both `args` and `arguments` for compatibility.

## Build and verification

`npm ci --ignore-scripts && npm run build` produces the static browser artifact
under `packages/shared-ui/dist`. All JavaScript/CSS is local; no CDN or cloud
provider is required. The esbuild resolver substitutes only the broad pi-ai
entrypoint, re-exporting its real EventStream and validators while excluding
unused provider SDK registration. The real Agent/agent-loop files remain intact.

Generation is currently returned as a completed response. Pi emits normal text
events when it arrives; this is not token-by-token native streaming. Unknown
token counts are zero, never estimated as measured usage. Each user task has a
six-model-call limit. Unit fixtures prove Pi's real tool loop and error flow,
but are explicitly not a substitute for on-device/model acceptance tests.
