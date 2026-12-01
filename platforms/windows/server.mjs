import http from 'node:http';
import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createFileTools, TOOL_SCHEMAS } from './file-tools.mjs';

const SELF = path.dirname(fileURLToPath(import.meta.url));
const BODY_LIMIT = 1024 * 1024;
export async function createHost({ port = 17840, modelPort = 17841, workspace = path.join(SELF, 'data', 'workspace'), uiRoot = path.resolve(SELF, '../../packages/shared-ui/dist'), modelName = 'Qwen3.5-2B Q4_K_M', backend = 'cpu' } = {}) {
  const files = await createFileTools(workspace);
  const inferenceBase = `http://127.0.0.1:${modelPort}`;
  const active = new Map();
  const ui = await fs.realpath(uiRoot);
  const origins = new Set([`http://127.0.0.1:${port}`, `http://localhost:${port}`]);
  function json(response, status, value) { response.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' }); response.end(JSON.stringify(value)); }
  async function body(request) {
    if (!/^application\/json(?:;|$)/i.test(request.headers['content-type'] ?? '')) throw Object.assign(new Error('Content-Type application/json is required.'), { status: 415 });
    let size = 0; const chunks = [];
    for await (const chunk of request) { size += chunk.length; if (size > BODY_LIMIT) throw Object.assign(new Error('Request body is too large.'), { status: 413 }); chunks.push(chunk); }
    try { return JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { throw Object.assign(new Error('Invalid JSON.'), { status: 400 }); }
  }
  const server = http.createServer(async (request, response) => {
    try {
      if (!['127.0.0.1', '::ffff:127.0.0.1'].includes(request.socket.remoteAddress)) return json(response, 403, { error: 'Loopback access only.' });
      const host = request.headers.host;
      if (host !== `127.0.0.1:${port}` && host !== `localhost:${port}`) return json(response, 403, { error: 'Unrecognized host.' });
      if (request.headers.origin && !origins.has(request.headers.origin)) return json(response, 403, { error: 'Cross-origin access is disabled.' });
      const url = new URL(request.url, `http://${host}`);
      if (request.method === 'GET' && url.pathname === '/api/status') {
        let ready = false; let error;
        try { const health = await fetch(`${inferenceBase}/health`, { signal: AbortSignal.timeout(2000) }); ready = health.ok; if (!ready) error = 'Local model is loading or unavailable.'; }
        catch { error = 'Local llama-server is unavailable.'; }
        return json(response, 200, { platform: 'windows', model: 'pocketai-local', models: [{ id: 'pocketai-local', name: modelName, installed: true }], backend, workspace: files.workspace, tools: TOOL_SCHEMAS.map(tool => tool.function.name), ready, ...(error ? { error } : {}) });
      }
      if (request.method === 'POST' && url.pathname === '/api/cancel') {
        const data = await body(request); const controller = active.get(data.requestId); if (controller) controller.abort(new Error('Cancelled by the user.'));
        return json(response, 200, { ok: true, cancelled: !!controller });
      }
      if (request.method === 'POST' && url.pathname === '/api/tools/execute') {
        const data = await body(request);
        try { return json(response, 200, { ok: true, result: await files.execute(data.name, data.args ?? data.arguments) }); }
        catch (error) { return json(response, 200, { ok: false, error: error.message }); }
      }
      if (request.method === 'POST' && url.pathname === '/api/generate') {
        const data = await body(request);
        if (typeof data.requestId !== 'string' || data.requestId.length > 160 || !data.requestId) return json(response, 400, { error: 'A requestId is required.' });
        if (!Array.isArray(data.messages) || data.messages.length < 1 || data.messages.length > 128) return json(response, 400, { error: 'messages must contain 1-128 entries.' });
        if (active.size) return json(response, 409, { error: 'The local model is busy. Cancel or wait for the active turn.' });
        if (data.tools !== undefined && (!Array.isArray(data.tools) || data.tools.length > 16)) return json(response, 400, { error: 'Invalid tools.' });
        const controller = new AbortController(); active.set(data.requestId, controller);
        const timer = setTimeout(() => controller.abort(new Error('Inference timed out after 180 seconds.')), 180000);
        try {
          const upstream = await fetch(`${inferenceBase}/v1/chat/completions`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, signal: controller.signal, body: JSON.stringify({ model: 'pocketai-local', messages: data.messages, ...(data.tools?.length ? { tools: data.tools, tool_choice: 'auto' } : {}), max_tokens: Math.min(1024, Math.max(1, Number(data.max_tokens) || 256)), temperature: Number.isFinite(data.temperature) ? Math.min(2, Math.max(0, data.temperature)) : 0.2, stream: false, chat_template_kwargs: { enable_thinking: false } }) });
          const result = await upstream.json();
          if (!upstream.ok) return json(response, upstream.status >= 400 && upstream.status < 600 ? upstream.status : 502, { error: result.error?.message ?? result.error ?? 'Local model rejected the request.' });
          return json(response, 200, result);
        } catch (error) { return json(response, controller.signal.aborted ? 499 : 502, { error: error.message }); }
        finally { clearTimeout(timer); active.delete(data.requestId); }
      }
      if (request.method !== 'GET' && request.method !== 'HEAD') return json(response, 405, { error: 'Method not allowed.' });
      const relative = decodeURIComponent(url.pathname === '/' ? 'index.html' : url.pathname.slice(1));
      const target = path.resolve(ui, relative);
      const delta = path.relative(ui, target);
      if (path.isAbsolute(delta) || delta === '..' || delta.startsWith(`..${path.sep}`)) return json(response, 403, { error: 'Path denied.' });
      const actual = await fs.realpath(target);
      const actualDelta = path.relative(ui, actual);
      if (path.isAbsolute(actualDelta) || actualDelta === '..' || actualDelta.startsWith(`..${path.sep}`)) return json(response, 403, { error: 'Path denied.' });
      const content = await fs.readFile(actual);
      const mime = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.svg': 'image/svg+xml', '.png': 'image/png' }[path.extname(actual)] ?? 'application/octet-stream';
      // Pi/TypeBox compiles local JSON schemas with Function. Network access
      // stays same-origin; model output is displayed using textContent.
      response.writeHead(200, { 'Content-Type': mime, 'Cache-Control': 'no-cache', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer', 'Content-Security-Policy': "default-src 'self'; connect-src 'self'; script-src 'self' 'unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'none'" });
      response.end(request.method === 'HEAD' ? undefined : content);
    } catch (error) { if (!response.headersSent) json(response, error.status ?? (error.code === 'ENOENT' ? 404 : 500), { error: error.message }); else response.end(); }
  });
  server.requestTimeout = 190000;
  server.headersTimeout = 10000;
  server.on('close', () => { for (const controller of active.values()) controller.abort(); });
  return { server, workspace: files.workspace, async listen() { await new Promise((resolve, reject) => { server.once('error', reject); server.listen(port, '127.0.0.1', resolve); }); return server.address(); } };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const configArg = process.argv.indexOf('--config');
  if (configArg < 0 || !process.argv[configArg + 1]) throw new Error('Use server.mjs --config <local configuration JSON>.');
  const config = JSON.parse(await fs.readFile(process.argv[configArg + 1], 'utf8'));
  const host = await createHost(config);
  await host.listen();
  console.log(`PocketAI host listening at http://127.0.0.1:${config.port}; model API is local-only.`);
  for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => { host.server.close(); setTimeout(() => process.exit(0), 500).unref(); });
}
