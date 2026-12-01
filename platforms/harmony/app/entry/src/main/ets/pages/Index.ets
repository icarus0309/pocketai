import webview from '@ohos.web.webview';
import common from '@ohos.app.ability.common';
import router from '@ohos.router';
import promptAction from '@ohos.promptAction';
import { PocketHostBridge } from './HostBridge';

@Entry
@Component
struct Index {
  private controller: webview.WebviewController = new webview.WebviewController();
  private bridge: PocketHostBridge = new PocketHostBridge();

  aboutToAppear(): void {
    this.bridge.configure(getContext(this) as common.UIAbilityContext, this.controller, (): void => {
      router.pushUrl({ url: 'pages/NativeChat' });
    });
  }

  build() {
    Column() {
      Row() {
        Text('PocketAI').fontSize(18).fontWeight(FontWeight.Medium).layoutWeight(1)
        Button('原生验证').fontSize(12).height(30)
          .onClick((): void => {
            if (!this.bridge.openNativePage()) promptAction.showToast({ message: '请等待当前本地推理结束' });
          })
      }.height(44).padding({ left: 16, right: 12 }).width('100%')
      Web({ src: $rawfile('pi/index.html'), controller: this.controller })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(false)
        .onlineImageAccess(false)
        .onLoadIntercept((event: OnLoadInterceptEvent): boolean => {
          const url: string = event.data.getRequestUrl().toLowerCase();
          return !(url === 'about:blank' || url.startsWith('resource://rawfile/pi/') ||
            url.startsWith('file:///data/storage/el1/bundle/entry/resources/rawfile/pi/') ||
            url.startsWith('file:///data/storage/el1/bundle/entry/resources/resfile/pi/'));
        })
        .javaScriptProxy({ object: this.bridge, name: 'PocketHarmony', methodList: ['postMessage'], controller: this.controller })
        .width('100%')
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F4F7F1')
  }
}
