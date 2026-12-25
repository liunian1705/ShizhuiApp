/**
 * 拼合预览 3D 视图（演示 / 板端资产共用）。
 *
 * 加载候选对应的两片拼合 GLB：
 * - 自动播放 snap 吸附动画（0.45s 缓出）
 * - 播放轻音效（rawfile/audio/snap.wav，可按 muted 关闭）
 * - 可开关 match_lines（匹配线）与 contact_patch（接触带）节点
 * - 资产缺失/加载失败时退回静态单片模型，不影响页面其余功能
 */
import { Scene, Node, Animation } from '@kit.ArkGraphics3D';
import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { common } from '@kit.AbilityKit';

@Component
export struct PairViewer {
  @Prop @Watch('onAssetChange') asset: string = '';
  @Prop snapAnim: string = 'snap';
  @Prop matchNodeName: string = 'match_lines';
  @Prop contactNodeName: string = 'contact_patch';
  @Prop muted: boolean = false;
  @Prop @Watch('onReplayTick') replayTick: number = 0;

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
    this.status = '加载拼合模型…';
    if (this.loadedScene !== undefined) {
      this.ownedScenes.push(this.loadedScene);
      this.loadedScene = undefined;
    }
    try {
      const s: Scene = await Scene.load($rawfile(path));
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
      this.status = '拼合模型加载失败，显示静态碎片';
    }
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
        Component3D({ scene: $rawfile('models/piece.glb'), modelType: ModelType.SURFACE })
          .width('100%')
          .height('100%')
      }

      Column() {
        Row({ space: 6 }) {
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
          Text(this.loading ? '加载拼合模型…' : (this.status.length > 0 ? this.status : '已吸附 ✓'))
            .fontSize(11)
            .fontColor(this.snapped && this.status.length === 0 ? '#1E7A4C' : '#6B7280')
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(10)
            .backgroundColor(this.snapped && this.status.length === 0 ? '#DFF5E8' : '#CCFFFFFF')
            .margin({ bottom: 6 })
        }

        Text(this.fallback && this.asset.length === 0 ? '点选候选卡片查看拼合预览 · 拖动旋转 · 双指缩放'
          : (this.fallback ? '单片演示 · 拖动旋转' : '拖动旋转 · 双指缩放'))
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
