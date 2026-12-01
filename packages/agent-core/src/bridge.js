/** Installs a Promise bridge over Android/ArkWeb/WKWebView or a localhost host. */
export function installHostBridge(scope = globalThis) {
  if (scope.PocketAIHost?.request) return scope.PocketAIHost;
  const pending = new Map();
  let nextId = 0;
  scope.PocketAIBridge = {
    ...(scope.PocketAIBridge ?? {}),
    resolve(id, envelope) {
      const request = pending.get(String(id));
      if (!request) return;
      pending.delete(String(id));
      clearTimeout(request.timer);
      try {
        const reply = typeof envelope === 'string' ? JSON.parse(envelope) : envelope;
        if (reply?.error != null) request.reject(new Error(String(reply.error)));
        else request.resolve(reply && Object.prototype.hasOwnProperty.call(reply, 'result') ? reply.result : reply);
      } catch (error) { request.reject(error); }
    },
  };
  const nativePost = scope.PocketAndroid?.postMessage
    ? (value) => scope.PocketAndroid.postMessage(JSON.stringify(value))
    : scope.PocketHarmony?.postMessage
      ? (value) => scope.PocketHarmony.postMessage(JSON.stringify(value))
      : scope.webkit?.messageHandlers?.pocketai?.postMessage
        ? (value) => scope.webkit.messageHandlers.pocketai.postMessage(value)
        : null;
  const host = {
    request(method, payload = {}) {
      if (nativePost) {
        return new Promise((resolve, reject) => {
          const id = String(++nextId);
          const timer = setTimeout(() => {
            pending.delete(id);
            reject(new Error(`${method} timed out`));
          }, method === 'generate' ? 600000 : 30000);
          pending.set(id, { resolve, reject, timer });
          try { nativePost({ id, method, payload }); }
          catch (error) { clearTimeout(timer); pending.delete(id); reject(error); }
        });
      }
      const route = {
        capabilities: '/api/status', generate: '/api/generate',
        executeTool: '/api/tools/execute', cancel: '/api/cancel',
      }[method];
      if (!route) return Promise.reject(new Error(`Host method unavailable: ${method}`));
      const body = method === 'executeTool' ? { ...payload, arguments: payload.args } : payload;
      return scope.fetch(route, method === 'capabilities' ? { cache: 'no-store' }
        : { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
        .then(async (response) => {
          const text = await response.text();
          let json;
          try { json = JSON.parse(text); } catch { throw new Error(`Host returned non-JSON (${response.status})`); }
          if (!response.ok) throw new Error(json.error || `Host HTTP ${response.status}`);
          return json;
        });
    },
  };
  scope.PocketAIHost = host;
  return host;
}

export function bridgeHost(bridge) {
  return {
    generate({ signal, ...payload }) { return bridge.request('generate', payload); },
    executeTool({ signal, ...payload }) { return bridge.request('executeTool', payload); },
    cancel(payload) { return bridge.request('cancel', payload).catch(() => undefined); },
  };
}
