import common from '@ohos.app.ability.common';
import webview from '@ohos.web.webview';
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import nativeProbe, { LocalLlmResult } from 'libentry.so';

interface ToolArguments { path?: string; content?: string; }
interface FunctionCall { name: string; arguments: string; }
interface ToolCall { id: string; type: string; function: FunctionCall; }
interface ChatMessage { role: string; content?: string | null; name?: string; tool_call_id?: string; tool_calls?: ToolCall[]; }
interface BridgePayload { requestId?: string; model?: string; messages?: ChatMessage[]; name?: string; args?: ToolArguments; }
interface BridgeRequest { id: string; method: string; payload: BridgePayload; }
interface LocalModel { id: string; name: string; installed: boolean; }
interface Capabilities {
  platform: string; model: string; ready: boolean; workspace: string; tools: string[]; models: LocalModel[];
  inference: string; cancellation: string;
  openChat: boolean;
}
interface FileWriteResult { path: string; bytes: number; }

export class PocketHostBridge {
  private context: common.UIAbilityContext | undefined = undefined;
  private controller: webview.WebviewController | undefined = undefined;
  private openNative: () => void = (): void => {};
  private cancelled: Set<string> = new Set<string>();
  private generationRunning: boolean = false;
  private writeSequence: number = 0;

  configure(context: common.UIAbilityContext, controller: webview.WebviewController, openNative: () => void): void {
    this.context = context; this.controller = controller; this.openNative = openNative;
    this.workspace();
  }

  postMessage(raw: string): void {
    if (raw.length > 200000) return;
    let request: BridgeRequest;
    try {
      request = JSON.parse(raw) as BridgeRequest;
      if (typeof request.id !== 'string' || typeof request.method !== 'string') return;
    } catch (exception) { return; }
    this.dispatch(request);
  }

  openNativePage(): boolean {
    if (this.generationRunning) return false;
    this.openNative();
    return true;
  }

  private async dispatch(request: BridgeRequest): Promise<void> {
    try { this.reply(request.id, await this.handle(request.method, request.payload), false); }
    catch (exception) { this.reply(request.id, JSON.stringify(String(exception)), true); }
  }

  private reply(id: string, value: string, error: boolean): void {
    if (this.controller === undefined) return;
    const field: string = error ? 'error' : 'result';
    const script: string = 'window.PocketAIBridge&&window.PocketAIBridge.resolve(' +
      JSON.stringify(id) + ',{' + JSON.stringify(field) + ':' + value + '});';
    this.controller.runJavaScript(script).catch((): void => {});
  }

  private async handle(method: string, payload: BridgePayload): Promise<string> {
    if (method === 'capabilities') return JSON.stringify(this.capabilities());
    if (method === 'openChat') {
      if (!this.openNativePage()) throw new Error('请等待当前本地推理结束');
      return '{"opened":true}';
    }
    if (method === 'cancel') {
      this.cancelled.add(payload.requestId ?? '');
      return '{"cancelled":true,"cooperative":true,"native_prefill_interruptible":false}';
    }
    if (method === 'executeTool') return this.executeTool(payload);
    if (method === 'generate') return await this.generate(payload);
    throw new Error('未实现的宿主方法：' + method);
  }

  private getContext(): common.UIAbilityContext {
    if (this.context === undefined) throw new Error('本地宿主尚未初始化');
    return this.context;
  }

  private exists(path: string): boolean {
    try { return fs.accessSync(path); } catch (exception) { return false; }
  }

  private workspace(): string {
    const root: string = this.getContext().filesDir + '/workspace';
    if (!this.exists(root)) fs.mkdirSync(root, true);
    const stat: fs.Stat = fs.lstatSync(root);
    if (stat.isSymbolicLink() || !stat.isDirectory()) throw new Error('工作区必须为应用沙箱内的普通目录');
    return root;
  }

  private safePath(relative: string, makeParents: boolean = false): string {
    if (relative.startsWith('/') || relative.indexOf('\\') >= 0 || relative.indexOf('\u0000') >= 0)
      throw new Error('路径必须位于工作区内');
    const components: string[] = relative.split('/').filter((part: string): boolean => part !== '' && part !== '.');
    if (components.some((part: string): boolean => part === '..')) throw new Error('禁止访问工作区之外的路径');
    let path: string = this.workspace();
    for (let index: number = 0; index < components.length; index++) {
      path += '/' + components[index];
      if (this.exists(path)) {
        if (fs.lstatSync(path).isSymbolicLink()) throw new Error('禁止通过符号链接访问文件');
      } else if (makeParents && index < components.length - 1) fs.mkdirSync(path);
    }
    return path;
  }

  private executeTool(payload: BridgePayload): string {
    const args: ToolArguments = payload.args ?? {};
    if (payload.name === 'list_files') {
      const path: string = this.safePath(args.path ?? '.');
      if (!fs.statSync(path).isDirectory()) throw new Error('指定路径不是目录');
      const names: string[] = fs.listFileSync(path, { recursion: false, listNum: 200 });
      return '{"ok":true,"result":' + JSON.stringify(names) + '}';
    }
    if (typeof args.path !== 'string' || args.path.length === 0 || args.path === '.') throw new Error('文件路径不能为空');
    if (payload.name === 'read_file') {
      const path: string = this.safePath(args.path);
      const stat: fs.Stat = fs.statSync(path);
      if (!stat.isFile() || stat.size > 65536) throw new Error('只能读取 64 KiB 以内的文本文件');
      return '{"ok":true,"result":' + JSON.stringify(fs.readTextSync(path)) + '}';
    }
    if (payload.name === 'write_file') {
      if (typeof args.content !== 'string') throw new Error('缺少文件内容');
      const bytes: Uint8Array = new util.TextEncoder().encodeInto(args.content);
      if (bytes.byteLength > 65536) throw new Error('写入内容不能超过 64 KiB');
      const path: string = this.safePath(args.path, true);
      if (this.exists(path) && !fs.statSync(path).isFile()) throw new Error('目标路径不是普通文件');
      const temp: string = path + '.pocket-' + Date.now().toString() + '-' + (++this.writeSequence).toString() + '.part';
      if (this.exists(temp)) throw new Error('临时文件已存在，请重试');
      const file: fs.File = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.NOFOLLOW);
      try {
        let written: number = 0;
        while (written < bytes.byteLength) {
          const part: Uint8Array = bytes.slice(written);
          const count: number = fs.writeSync(file.fd, part.buffer as ArrayBuffer);
          if (count <= 0) throw new Error('无法完成文件写入');
          written += count;
        }
      } finally { fs.closeSync(file); }
      fs.renameSync(temp, path);
      const result: FileWriteResult = { path: args.path, bytes: bytes.byteLength };
      return '{"ok":true,"result":' + JSON.stringify(result) + '}';
    }
    throw new Error('工具未启用：' + payload.name);
  }

  private modelReady(id: string): boolean {
    const root: string = this.getContext().filesDir + '/models/' + id;
    const required: string[] = ['config.json', 'llm_config.json', 'llm.mnn', 'llm.mnn.weight'];
    for (const name of required) {
      if (!this.exists(root + '/' + name) || !fs.statSync(root + '/' + name).isFile()) return false;
    }
    return this.exists(root + '/tokenizer.txt') || this.exists(root + '/tokenizer.mtok');
  }

  private capabilities(): Capabilities {
    const ids: string[] = ['qwen3.5-2b-mnn', 'qwen3.5-0.8b-mnn', 'qwen3.5-4b-mnn'];
    const models: LocalModel[] = ids.map((id: string): LocalModel => {
      return { id: id, name: id.replace('-mnn', ''), installed: this.modelReady(id) };
    });
    const ready: LocalModel | undefined = models.find((model: LocalModel): boolean => model.installed);
    return {
      platform: 'harmony', model: ready?.id ?? 'qwen3.5-0.8b-mnn', ready: ready !== undefined,
      workspace: this.workspace(), tools: ['list_files', 'read_file', 'write_file'], models: models,
      openChat: false,
      inference: 'MNN 3.6.2 CPU; Pi role messages; not yet device-validated',
      cancellation: 'suppresses result after native inference; native prefill is not interruptible'
    };
  }

  private async generate(payload: BridgePayload): Promise<string> {
    if (this.generationRunning) throw new Error('另一项本地推理正在运行');
    const model: string = payload.model ?? this.capabilities().model;
    if (!['qwen3.5-2b-mnn', 'qwen3.5-0.8b-mnn', 'qwen3.5-4b-mnn'].includes(model) || !this.modelReady(model))
      throw new Error('模型文件尚未就绪，请先准备完整 MNN 模型包');
    if (payload.messages === undefined || payload.messages.length === 0 || payload.messages.length > 32)
      throw new Error('消息数量必须为 1 至 32 条');
    const messages: string[] = payload.messages.map((message: ChatMessage): string => {
      if (!['system', 'user', 'assistant', 'tool'].includes(message.role)) throw new Error('无效消息角色');
      return JSON.stringify(message);
    });
    const id: string = payload.requestId ?? '';
    if (this.cancelled.has(id)) { this.cancelled.delete(id); throw new Error('任务已取消'); }
    this.generationRunning = true;
    try {
      const config: string = this.getContext().filesDir + '/models/' + model + '/config.json';
      const result: LocalLlmResult = await nativeProbe.runLocalChat(config, messages);
      if (this.cancelled.has(id)) throw new Error('任务已取消，原生推理已结束');
      if (result.code !== 0) throw new Error('本地推理返回 ' + result.code.toString() + '：' + result.log);
      return '{"text":' + JSON.stringify(result.output) + '}';
    } finally { this.generationRunning = false; this.cancelled.delete(id); }
  }
}
