export interface ProbeResult {
  code: number;
  log: string;
}

export interface LocalLlmResult {
  code: number;
  output: string;
  log: string;
}

export const runProbe: (runAdd: boolean) => Promise<ProbeResult>;
export const runLocalLlm: (configPath: string, prompt: string) => Promise<LocalLlmResult>;
export const runLocalChat: (configPath: string, messagesJson: string[]) => Promise<LocalLlmResult>;

interface NativeProbe {
  runProbe(runAdd: boolean): Promise<ProbeResult>;
  runLocalLlm(configPath: string, prompt: string): Promise<LocalLlmResult>;
  runLocalChat(configPath: string, messagesJson: string[]): Promise<LocalLlmResult>;
}

declare const nativeProbe: NativeProbe;
export default nativeProbe;
