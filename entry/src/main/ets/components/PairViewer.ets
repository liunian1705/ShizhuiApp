/**
 * 拼合预览 3D 视图（演示 / 板端资产共用）。
 *
 * 加载候选对应的两片拼合 GLB：
 * - 自动播放 snap 吸附动画（0.45s 缓出）
 * - 播放轻音效（rawfile/audio/snap.wav，可按 muted 关闭）
 * - 可开关 match_lines（匹配线）与 contact_patch（接触带）节点
 * - 演示数据加载 rawfile 资产；板端数据按 URL 下载真实 GLB 到应用沙盒后加载
 * - 资产缺失/加载失败时显示占位提示，不再用内置示例模型冒充真实结果
 */
import { Scene, Node, Animation } from '@kit.ArkGraphics3D';
import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';

@Component
export struct PairViewer {
  @Prop @Watch('onAssetChange') asset: string = '';
  @Prop snapAnim: string = 'snap';
  @Prop matchNodeName: string = 'match_lines';
  @Prop contactNodeName: string = 'contact_patch';
  @Prop muted: boolean = false;
  @Prop @Watch('onReplayTick') replayTick: number = 0;
  /** 模型来源标签：板端真实模型 / 内置演示模型 */
  @Prop modelTag: string = '';

  @State loadedScene: Scene | undefined = undefined;
  @State loading: boolean = false;
  @State status: string = '';
  @State matchVisible: boolean = true;
  @State snapped: boolean = false;
  @State fallback: boolean = true;

  private anim: Animation | undefined = undefined;
  private lineNode: Node | undefined = undefined;
  private contactNode: Node | undefined = undefined;
  private ownedScenes: Scene[] = [];
  private loadSeq: number = 0;
  private soundPool: media.SoundPool | undefined = undefined;
  private soundId: number = -1;
  private soundTried: boolean = false;

  aboutToAppear(): void {
    this.onAssetChange();
  }

  aboutToDisappear(): void {
    this.loadSeq++;
    for (let i = 0; i < this.ownedScenes.length; i++) {
      try {
        this.ownedScenes[i].destroy();
      } catch (e) {
      }
    }
    this.ownedScenes = [];
    if (this.soundPool !== undefined) {
      const pool: media.SoundPool = this.soundPool;
      this.soundPool = undefined;
      pool.release().catch((e: Error) => {
      });
    }
  }

  private onAssetChange(): void {
    this.openAsset();
  }

  onReplayTick(): void {
    if (this.asset.length > 0) {
      this.playSnap();
    }
  }

  private async openAsset(): Promise<void> {
    const seq: number = ++this.loadSeq;
    const path: string = this.asset;
    this.snapped = false;
    if (path.length === 0) {
      this.loadedScene = undefined;
      this.fallback = true;
      this.anim = undefined;
      this.lineNode = undefined;
      this.contactNode = undefined;
      this.status = '';
      this.loading = false;
      return;
    }
    this.loading = true;
    const remote: boolean = /^https?:\/\//i.test(path);
    this.status = remote ? '下载拼合模型…' : '加载拼合模型…';
    if (this.loadedScene !== undefined) {
      this.ownedScenes.push(this.loadedScene);
      this.loadedScene = undefined;
    }
    try {
      let s: Scene;
      if (remote) {
        const localPath: string = await this.downloadModel(path);
        if (seq !== this.loadSeq) {
          return;
        }
        this.status = '加载拼合模型…';
        s = await this.loadLocalScene(localPath);
      } else {
        s = await Scene.load($rawfile(path));
      }
      if (seq !== this.loadSeq) {
        s.destroy();
        return;
      }
      this.anim = this.findAnimation(s, this.snapAnim);
      this.lineNode = this.findNode(s, this.matchNodeName);
      this.contactNode = this.findNode(s, this.contactNodeName);
      this.applyLineVisibility();
      if (this.anim !== undefined) {
        this.anim.onFinished(() => {
          this.snapped = true;
        });
      }
      this.loadedScene = s;
      this.fallback = false;
      this.loading = false;
      this.status = '';
      this.playSnap();
    } catch (e) {
      if (seq !== this.loadSeq) {
        return;
      }
      this.loadedScene = undefined;
      this.fallback = true;
      this.loading = false;
      this.anim = undefined;
      this.lineNode = undefined;
      this.contactNode = undefined;
      const msg: string = (e as Error).message ?? '';
      const shortMsg: string = msg.length > 48 ? msg.substring(0, 48) + '…' : msg;
      this.status = shortMsg.length > 0 ? `模型加载失败：${shortMsg}` : '模型加载失败';
    }
  }

  /** 把板端返回的真实 GLB 下载到应用沙盒，供 ArkGraphics3D 用绝对路径加载 */
  private async downloadModel(url: string): Promise<string> {
    const ctx: common.UIAbilityContext | undefined =
      this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (ctx === undefined) {
      throw new Error('无法获取应用上下文');
    }
    const dir: string = ctx.filesDir + '/model_cache';
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir);
    }
    const filePath: string = dir + '/' + this.cacheName(url) + '.glb';
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(url, {
        method: http.RequestMethod.GET,
        header: { 'Cache-Control': 'no-cache' },
        connectTimeout: 10000,
        readTimeout: 120000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      });
      if (resp.responseCode !== 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      const buf: ArrayBuffer = resp.result as ArrayBuffer;
      if (buf === undefined || buf.byteLength < 20) {
        throw new Error('模型文件为空');
      }
      const head: Uint8Array = new Uint8Array(buf, 0, 4);
      if (head[0] !== 0x67 || head[1] !== 0x6C || head[2] !== 0x54 || head[3] !== 0x46) {
        throw new Error('返回内容不是有效的 GLB 模型');
      }
      let file: fs.File | undefined = undefined;
      try {
        file = fs.openSync(filePath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        fs.writeSync(file.fd, buf);
      } finally {
        if (file !== undefined) {
          fs.closeSync(file.fd);
        }
      }
      return filePath;
    } finally {
      req.destroy();
    }
  }

  /** 沙盒绝对路径优先；不同系统版本对 file:// / fileURI 的兼容性不同，依次尝试 */
  private async loadLocalScene(localPath: string): Promise<Scene> {
    const tries: string[] = [localPath];
    try {
      const uri: string = fileUri.getUriFromPath(localPath);
      if (uri !== localPath) {
        tries.push(uri);
      }
    } catch (e) {
    }
    let last: Error = new Error('无法加载本地模型');
    for (let i = 0; i < tries.length; i++) {
      try {
        return await Scene.load(tries[i]);
      } catch (e) {
        last = e as Error;
      }
    }
    throw last;
  }

  private cacheName(url: string): string {
    let h: number = 0;
    for (let i = 0; i < url.length; i++) {
      h = (h * 31 + url.charCodeAt(i)) | 0;
    }
    return 'm' + (h >>> 0).toString(16);
  }

  private findAnimation(scene: Scene, name: string): Animation | undefined {
    const list: Animation[] = scene.animations;
    for (let i = 0; i < list.length; i++) {
      if (name.length === 0 || list[i].name === name) {
        return list[i];
      }
    }
    return list.length > 0 ? list[0] : undefined;
  }

  private findNode(scene: Scene, name: string): Node | undefined {
    if (name.length === 0) {
      return undefined;
    }
    const paths: string[] = [name, '/' + name, 'pair_root/' + name, '/pair_root/' + name];
    for (let i = 0; i < paths.length; i++) {
      const n: Node | null = scene.getNodeByPath(paths[i]);
      if (n !== null) {
        return n;
      }
    }
    const root: Node | null = scene.root;
    if (root !== null) {
      const found: Node | null = this.searchNode(root, name);
      if (found !== null) {
        return found;
      }
    }
    return undefined;
  }

  private searchNode(node: Node, name: string): Node | null {
    if (node.name === name) {
      return node;
    }
    const kids = node.children;
    const n: number = kids.count();
    for (let i = 0; i < n; i++) {
      const child: Node | null = kids.get(i);
      if (child !== null) {
        const r: Node | null = this.searchNode(child, name);
        if (r !== null) {
          return r;
        }
      }
    }
    return null;
  }

  private applyLineVisibility(): void {
    try {
      if (this.lineNode !== undefined) {
        this.lineNode.visible = this.matchVisible;
      }
      if (this.contactNode !== undefined) {
        this.contactNode.visible = this.matchVisible;
      }
    } catch (e) {
    }
  }

  private playSnap(): void {
    this.snapped = false;
    this.applyLineVisibility();
    if (this.anim === undefined) {
      this.snapped = true;
      return;
    }
    try {
      this.anim.stop();
      this.anim.start();
    } catch (e) {
    }
    this.playTickSound();
  }

  private async playTickSound(): Promise<void> {
    if (this.muted) {
      return;
    }
    if (this.soundPool === undefined && !this.soundTried) {
      this.soundTried = true;
      try {
        const ctx: common.Context | undefined = this.getUIContext().getHostContext();
        if (ctx === undefined) {
          return;
        }
        const pool: media.SoundPool = await media.createSoundPool(2, {
          usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
          rendererFlags: 0
        });
        const fd = ctx.resourceManager.getRawFdSync('audio/snap.wav');
        const id: number = await pool.load(fd.fd, fd.offset, fd.length);
        this.soundPool = pool;
        this.soundId = id;
      } catch (e) {
        this.soundPool = undefined;
        return;
      }
    }
    if (this.soundPool !== undefined && this.soundId >= 0) {
      try {
        this.soundPool.play(this.soundId).catch((e: Error) => {
        });
      } catch (e) {
      }
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.loadedScene !== undefined) {
        Component3D({ scene: this.loadedScene, modelType: ModelType.SURFACE })
          .width('100%')
          .height('100%')
      } else {
        Column({ space: 8 }) {
          Text(this.loading ? (this.status.length > 0 ? this.status : '正在加载模型…')
            : (this.status.length > 0 ? this.status : '暂无 3D 模型'))
            .fontSize(13)
            .fontColor('#4A4F57')
            .textAlign(TextAlign.Center)
            .padding({ left: 16, right: 16 })
          if (!this.loading && this.asset.length === 0) {
            Text('匹配完成后，这里显示根据视频重建的真实片体或拼合模型')
              .fontSize(11)
              .fontColor('#7A828E')
              .textAlign(TextAlign.Center)
              .padding({ left: 24, right: 24 })
          }
        }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
      }

      Column() {
        Row({ space: 6 }) {
          if (this.loadedScene !== undefined && this.modelTag.length > 0) {
            Text(this.modelTag)
              .fontSize(10)
              .fontColor('#FFFFFF')
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .borderRadius(9)
              .backgroundColor('#66000000')
          }
          Blank()
          Text(this.matchVisible ? '匹配线 开' : '匹配线 关')
            .fontSize(11)
            .fontColor(this.matchVisible ? '#FFFFFF' : '#4A4F57')
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(10)
            .backgroundColor(this.matchVisible ? '#CC8A3A' : '#E3E6EC')
            .onClick(() => {
              this.matchVisible = !this.matchVisible;
              this.applyLineVisibility();
            })
          Text('重播')
            .fontSize(11)
            .fontColor('#FFFFFF')
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(10)
            .backgroundColor('#66808F')
            .onClick(() => {
              this.playSnap();
            })
        }
        .width('100%')

        Blank()

        if (this.loading || this.status.length > 0 || this.snapped) {
          Text(this.loading ? (this.status.length > 0 ? this.status : '加载拼合模型…')
            : (this.status.length > 0 ? this.status : '已吸附 ✓'))
            .fontSize(11)
            .fontColor(this.snapped && this.status.length === 0 ? '#1E7A4C' : '#6B7280')
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(10)
            .backgroundColor(this.snapped && this.status.length === 0 ? '#DFF5E8' : '#CCFFFFFF')
            .margin({ bottom: 6 })
        }

        Text(this.asset.length === 0 ? '点选候选卡片查看拼合预览 · 拖动旋转 · 双指缩放'
          : (this.loading ? '正在获取模型…'
            : (this.fallback ? '模型未加载 · 请检查板端连接' : '拖动旋转 · 双指缩放')))
          .fontSize(11)
          .fontColor('#FFFFFF')
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor('#66000000')
      }
      .width('100%')
      .height('100%')
      .padding({ top: 6, right: 6, bottom: 8 })
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
  }
}
