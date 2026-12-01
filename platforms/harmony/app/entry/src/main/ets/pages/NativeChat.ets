import nativeProbe, { LocalLlmResult, ProbeResult } from 'libentry.so';
import common from '@ohos.app.ability.common';
import fs from '@ohos.file.fs';

@Entry
@Component
struct NativeChat {
  @State private running: boolean = false;
  @State private prompt: string = '';
  @State private submittedPrompt: string = '';
  @State private answer: string = '';
  @State private chatStatus: string = '等待检查本地模型';
  @State private modelConfigPath: string = '';
  @State private modelConfigPresent: boolean = false;
  @State private modelStatus: string = '正在初始化模型目录';
  @State private llmLog: string = '尚未运行文本模型。';
  @State private showDiagnostics: boolean = false;
  @State private probeStatus: string = '设备探针尚未运行';
  @State private capabilityLog: string = '展开后可读取设备能力或验证 NPU 卷积。';

  aboutToAppear(): void {
    this.prepareModelDirectory();
  }

  private prepareModelDirectory(): void {
    if (this.running) {
      return;
    }
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const modelDirectory: string = context.filesDir + '/models/qwen3.5-0.8b-mnn';
      this.modelConfigPath = modelDirectory + '/config.json';
      if (!fs.accessSync(modelDirectory)) {
        fs.mkdirSync(modelDirectory, true);
      }
      if (!fs.statSync(modelDirectory).isDirectory()) {
        throw new Error('模型路径不是目录');
      }
      this.modelConfigPresent = fs.accessSync(this.modelConfigPath) &&
        fs.statSync(this.modelConfigPath).isFile() && fs.statSync(this.modelConfigPath).size > 0;
      this.modelStatus = this.modelConfigPresent ?
        '已发现 config.json；权重完整性和实际推理由发送时检查。' :
        '尚未安装模型。请将完整 MNN 模型文件推送到下方目录，再点击“检查模型文件”。';
      this.chatStatus = this.modelConfigPresent ? '配置文件可用，等待输入问题' : '等待传入本地模型';
    } catch (exception) {
      const error = exception as Error;
      this.modelConfigPresent = false;
      this.modelStatus = '模型目录检查失败：' + error.message;
      this.chatStatus = '本地模型文件尚未就绪';
    }
  }

  private async send(): Promise<void> {
    const question: string = this.prompt.trim();
    if (this.running || question.length === 0) {
      return;
    }
    if (!this.modelConfigPresent) {
      this.chatStatus = '请先传入完整本地模型并检查文件';
      return;
    }
    this.running = true;
    this.submittedPrompt = question;
    this.prompt = '';
    this.answer = '';
    this.chatStatus = '正在本机 CPU 上加载并生成；首次加载可能较慢…';
    this.llmLog = '本地原生工作线程正在执行。';
    try {
      const result: LocalLlmResult = await nativeProbe.runLocalLlm(this.modelConfigPath, question);
      this.answer = result.output;
      this.llmLog = result.log;
      if (result.code === 0 && result.output.trim().length > 0) {
        this.chatStatus = '本机 CPU 推理完成';
      } else if (result.code === 0) {
        this.chatStatus = '推理结束但未返回正文，请查看运行详情';
        this.showDiagnostics = true;
      } else {
        this.chatStatus = `本地推理未完成，返回码：${result.code}`;
        this.showDiagnostics = true;
      }
    } catch (exception) {
      const error = exception as Error;
      this.chatStatus = '无法完成本地推理';
      this.llmLog = error.message;
      this.showDiagnostics = true;
    } finally {
      this.running = false;
    }
  }

  private async executeProbe(runConv: boolean): Promise<void> {
    if (this.running) {
      return;
    }
    this.running = true;
    this.probeStatus = runConv ? '正在执行 CANN 单算子卷积…' : '正在读取设备能力…';
    this.capabilityLog = '正在原生线程中运行，请稍候。';
    try {
      const result: ProbeResult = await nativeProbe.runProbe(runConv);
      this.capabilityLog = result.log;
      this.probeStatus = result.code === 0 ?
        (runConv ? 'CANN 单算子与数值校验通过（未采硬件 trace）' : '设备能力读取完成') :
        `探针返回码：${result.code}，请查看日志`;
    } catch (exception) {
      const error = exception as Error;
      this.probeStatus = '设备探针未完成';
      this.capabilityLog = error.message;
    } finally {
      this.running = false;
    }
  }

  build() {
    Column({ space: 10 }) {
      Text('口袋 AI · 本地对话')
        .fontSize(25).fontWeight(FontWeight.Bold).fontColor('#102536').width('100%')
      Text('Qwen3.5 0.8B · CPU · 单轮离线文本')
        .fontSize(13).fontColor('#526676').width('100%')

      Scroll() {
        Column({ space: 12 }) {
          Text('模型文件就绪后可断网使用。每次发送只处理当前问题，首次运行需要加载模型。')
            .fontSize(13).fontColor('#334B5D').lineHeight(21).width('100%')
            .padding(12).backgroundColor('#E6F3EE').borderRadius(10)
          TextArea({ text: this.prompt, placeholder: '输入问题，例如：用三句话介绍西安' })
            .id('chatPrompt').height(100).maxLength(2048).fontSize(16)
            .backgroundColor('#FFFFFF').borderRadius(10).enabled(!this.running)
            .onChange((value: string): void => { this.prompt = value; })
          Row({ space: 10 }) {
            Button('示例：介绍西安')
              .id('exampleXian').fontSize(13).enabled(!this.running)
              .onClick(() => { this.prompt = '请用两句话介绍西安。'; })
            Button('清空问题')
              .id('clearPrompt').fontSize(13).enabled(!this.running)
              .onClick(() => { this.prompt = ''; })
          }.width('100%')
          Button(this.running ? '本地任务运行中…' : '发送到本地模型')
            .id('chatSend').width('100%').backgroundColor('#126A58')
            .enabled(!this.running && this.modelConfigPresent && this.prompt.trim().length > 0)
            .onClick(() => { this.send(); })
          Text(this.chatStatus)
            .id('chatStatus').fontSize(14).fontWeight(FontWeight.Medium)
            .fontColor('#183D58').width('100%')

          if (this.submittedPrompt.length > 0) {
            Text('我的问题：' + this.submittedPrompt)
              .fontSize(14).fontColor('#334B5D').lineHeight(21).width('100%')
              .copyOption(CopyOptions.InApp)
          }
          Text(this.answer.length > 0 ? this.answer : '等待本地模型返回正文。')
            .id('chatAnswer').fontSize(16).fontColor('#102536').lineHeight(25)
            .width('100%').constraintSize({ minHeight: 100 }).padding(14)
            .backgroundColor('#FFFFFF').borderRadius(10).copyOption(CopyOptions.InApp)

          Text(this.modelStatus)
            .id('modelStatus').fontSize(12).fontColor('#526676').lineHeight(19).width('100%')
          Text(this.modelConfigPath.length > 0 ? this.modelConfigPath : '模型路径初始化中…')
            .id('modelConfigPath').fontSize(11).fontColor('#526676').width('100%')
            .copyOption(CopyOptions.InApp)
          Button('检查模型文件')
            .id('checkModelFiles').fontSize(13).enabled(!this.running)
            .onClick(() => { this.prepareModelDirectory(); })
          Divider().color('#D9E2E8')
          Button(this.showDiagnostics ? '收起运行详情' : '展开运行详情与设备探针')
            .id('diagnosticToggle').fontSize(13).width('100%').backgroundColor('#183D58')
            .onClick(() => { this.showDiagnostics = !this.showDiagnostics; })
          if (this.showDiagnostics) {
            Text('文本模型运行日志')
              .fontSize(14).fontWeight(FontWeight.Medium).width('100%')
            Text(this.llmLog)
              .id('llmLog').fontFamily('monospace').fontSize(11).lineHeight(17)
              .fontColor('#DDECF5').padding(12).width('100%')
              .backgroundColor('#102536').borderRadius(10).copyOption(CopyOptions.InApp)
            Row({ space: 8 }) {
              Button('读取设备能力')
                .id('readCapabilities').layoutWeight(1).enabled(!this.running)
                .backgroundColor('#126A58').fontSize(13)
                .onClick(() => { this.executeProbe(false); })
              Button('验证 NPU 卷积')
                .id('runNpuConv').layoutWeight(1).enabled(!this.running)
                .backgroundColor('#183D58').fontSize(13)
                .onClick(() => { this.executeProbe(true); })
            }.width('100%')
            Text(this.probeStatus).id('probeStatus').fontSize(13).width('100%')
            Text('微型卷积使用华为公开 CANN 单算子通路；文本聊天当前使用 CPU。未采硬件 trace。')
              .fontSize(11).fontColor('#526676').lineHeight(18).width('100%')
            Text(this.capabilityLog)
              .id('capabilityLog').fontFamily('monospace').fontSize(11).lineHeight(17)
              .fontColor('#DDECF5').padding(12).width('100%')
              .backgroundColor('#102536').borderRadius(10).copyOption(CopyOptions.InApp)
          }
        }.width('100%').padding({ bottom: 12 })
      }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
    }
    .padding({ top: 22, left: 18, right: 18, bottom: 12 })
    .width('100%').height('100%').backgroundColor('#F3F6F8')
  }
}
