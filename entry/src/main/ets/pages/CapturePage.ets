/**
 * 采集页 MVP（B2）
 * 快速模式：不要求基准卡，绕拍一段（建议 10–20 秒，手动停止），交给板端做无尺度（相似变换）匹配
 * 精细模式：基准卡 / 参照物 / 输入尺寸，输出可换算 mm 的数据
 *
 * 已实现：Camera Kit 预览、手动开始/停止录制、构图引导框、录制后抽帧质检（锐度/过曝光）
 * 未实现：四角 ArUco 实时检测（需要 NAPI + OpenCV，先保留静态引导框与说明）
 */
import { router, promptAction } from '@kit.ArkUI';
import { common, abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { camera } from '@kit.CameraKit';
import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';

interface QcStat {
  pass: boolean;
  median: number;
  worstSecond: number;
  over: number;
  under: number;
  message: string;
  frames: number;
}

interface SharpMetrics {
  sharp: number;
  over: number;
  under: number;
}

interface CaptureRouteParams {
  videoPath: string;
  cardPath: string;
  pieceId: string;
  mode: string;
  scaleSource: string;
  scaleValue: number;
  reference: string;
}

@Entry
@Component
struct CapturePage {
  private xController: XComponentController = new XComponentController();
  private manager: camera.CameraManager | undefined = undefined;
  private cameraInput: camera.CameraInput | undefined = undefined;
  private previewOutput: camera.PreviewOutput | undefined = undefined;
  private videoOutput: camera.VideoOutput | undefined = undefined;
  private session: camera.CaptureSession | undefined = undefined;
  private recorder: media.AVRecorder | undefined = undefined;
  private recordFile: fs.File | undefined = undefined;
  private timer: number = -1;
  private recordStart: number = 0;
  private videoProfile: camera.VideoProfile | undefined = undefined;

  @State pieceId: string = 'P03';
  @State mode: string = 'quick';           // quick | fine
  @State scaleSource: string = 'aruco';    // aruco | reference | caliper
  @State reference: string = 'A4';         // A4 | CARD | COIN
  @State chordMm: string = '78.4';
  @State surfaceId: string = '';
  @State cameraReady: boolean = false;
  @State cameraMsg: string = '正在打开相机…';
  @State recording: boolean = false;
  @State elapsed: number = 0;
  @State hasVideo: boolean = false;
  @State qcState: string = 'idle';         // idle | analyzing | pass | fail
  @State qcMedian: number = 0;
  @State qcWorst: number = 0;
  @State qcOver: number = 0;
  @State qcUnder: number = 0;
  @State qcFrames: number = 0;
  @State qcMsg: string = '';

  private videoPath: string = '';
  private cardPath: string = '';

  aboutToDisappear(): void {
    this.stopTimer();
    this.releaseCamera();
  }

  private hostContext(): common.Context | undefined {
    return this.getUIContext().getHostContext();
  }

  private async requestPermissions(): Promise<boolean> {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return false;
    }
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const perms: Array<Permissions> = ['ohos.permission.CAMERA', 'ohos.permission.MICROPHONE'];
      const result = await atManager.requestPermissionsFromUser(ctx, perms);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (e) {
      return false;
    }
  }

  private pickProfile(list: camera.Profile[]): camera.Profile {
    for (let i = 0; i < list.length; i++) {
      if (list[i].size.width === 1920 && list[i].size.height === 1080) {
        return list[i];
      }
    }
    return list[0];
  }

  private pickVideoProfile(list: camera.VideoProfile[]): camera.VideoProfile {
    for (let i = 0; i < list.length; i++) {
      if (list[i].size.width === 1920 && list[i].size.height === 1080 && list[i].frameRateRange.max >= 30) {
        return list[i];
      }
    }
    return list[0];
  }

  private async initCamera(): Promise<void> {
    if (this.surfaceId.length === 0) {
      return;
    }
    const granted: boolean = await this.requestPermissions();
    if (!granted) {
      this.cameraMsg = '没有相机/麦克风权限，无法预览';
      return;
    }
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const manager: camera.CameraManager = camera.getCameraManager(ctx);
      const devices: camera.CameraDevice[] = manager.getSupportedCameras();
      let device: camera.CameraDevice | undefined = undefined;
      for (let i = 0; i < devices.length; i++) {
        if (devices[i].cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK) {
          device = devices[i];
          break;
        }
      }
      if (device === undefined && devices.length > 0) {
        device = devices[0];
      }
      if (device === undefined) {
        throw new Error('没有可用相机');
      }
      const input: camera.CameraInput = manager.createCameraInput(device);
      await input.open();
      const capability: camera.CameraOutputCapability =
        manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_VIDEO);
      const preview: camera.PreviewOutput =
        manager.createPreviewOutput(this.pickProfile(capability.previewProfiles), this.surfaceId);
      const session: camera.CaptureSession = manager.createCaptureSession();
      session.beginConfig();
      session.addInput(input);
      session.addOutput(preview);
      await session.commitConfig();
      await session.start();
      try {
        session.setZoomRatio(1.0);
      } catch (e) {
      }
      this.manager = manager;
      this.cameraInput = input;
      this.previewOutput = preview;
      this.session = session;
      this.videoProfile = this.pickVideoProfile(capability.videoProfiles);
      this.cameraReady = true;
      this.cameraMsg = '';
    } catch (e) {
      this.cameraMsg = '相机初始化失败：' + (e as Error).message;
    }
  }

  private stopTimer(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private timerTick(): void {
    this.elapsed = (Date.now() - this.recordStart) / 1000;
  }

  private async startRecording(): Promise<void> {
    if (!this.cameraReady || this.recording) {
      return;
    }
    const ctx: common.Context | undefined = this.hostContext();
    const manager = this.manager;
    const session = this.session;
    const videoProfile = this.videoProfile;
    if (ctx === undefined || manager === undefined || session === undefined || videoProfile === undefined) {
      return;
    }
    try {
      const path: string = ctx.cacheDir + '/capture_' + this.pieceId + '_' + Date.now().toString() + '.mp4';
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      const recorder: media.AVRecorder = await media.createAVRecorder();
      const profile: media.AVRecorderProfile = {
        audioBitrate: 96000,
        audioChannels: 1,
        audioCodec: media.CodecMimeType.AUDIO_AAC,
        audioSampleRate: 48000,
        fileFormat: media.ContainerFormatType.CFT_MPEG_4,
        videoBitrate: 8000000,
        videoCodec: media.CodecMimeType.VIDEO_AVC,
        videoFrameWidth: videoProfile.size.width,
        videoFrameHeight: videoProfile.size.height,
        videoFrameRate: videoProfile.frameRateRange.max
      };
      const config: media.AVRecorderConfig = {
        audioSourceType: media.AudioSourceType.AUDIO_SOURCE_TYPE_MIC,
        videoSourceType: media.VideoSourceType.VIDEO_SOURCE_TYPE_SURFACE_YUV,
        profile: profile,
        url: 'fd://' + file.fd.toString(),
        rotation: 90
      };
      await recorder.prepare(config);
      const surfaceId: string = await recorder.getInputSurface();
      const output: camera.VideoOutput = manager.createVideoOutput(videoProfile, surfaceId);

      await session.stop();
      session.beginConfig();
      session.addOutput(output);
      await session.commitConfig();
      await session.start();
      await recorder.start();

      this.recorder = recorder;
      this.videoOutput = output;
      this.recordFile = file;
      this.videoPath = path;
      this.recording = true;
      this.hasVideo = false;
      this.qcState = 'idle';
      this.elapsed = 0;
      this.recordStart = Date.now();
      this.stopTimer();
      this.timer = setInterval(() => {
        this.timerTick();
      }, 200);
    } catch (e) {
      this.cameraMsg = '录制启动失败：' + (e as Error).message;
    }
  }

  private async stopRecording(): Promise<void> {
    if (!this.recording) {
      return;
    }
    this.recording = false;
    this.stopTimer();
    const durationSec: number = (Date.now() - this.recordStart) / 1000;
    this.elapsed = durationSec;
    const session = this.session;
    const output = this.videoOutput;
    const recorder = this.recorder;
    const file = this.recordFile;
    this.recorder = undefined;
    this.videoOutput = undefined;
    this.recordFile = undefined;

    if (recorder !== undefined) {
      try {
        await recorder.stop();
      } catch (e) {
      }
      try {
        await recorder.release();
      } catch (e) {
      }
    }
    if (session !== undefined) {
      try {
        await session.stop();
        session.beginConfig();
        if (output !== undefined) {
          session.removeOutput(output);
        }
        await session.commitConfig();
        await session.start();
      } catch (e) {
      }
    }
    if (output !== undefined) {
      try {
        output.release();
      } catch (e) {
      }
    }
    if (file !== undefined) {
      try {
        fs.closeSync(file);
      } catch (e) {
      }
    }
    this.hasVideo = true;
    await this.runQc(durationSec);
  }

  private metrics(buffer: ArrayBuffer, w: number, h: number): SharpMetrics {
    const data = new Uint8Array(buffer);
    const gray = new Uint8Array(w * h);
    let over: number = 0;
    let under: number = 0;
    for (let i = 0; i < w * h; i++) {
      const r: number = data[i * 4];
      const g: number = data[i * 4 + 1];
      const b: number = data[i * 4 + 2];
      gray[i] = (r + g + b) / 3;
      if (r > 250 && g > 250 && b > 250) {
        over++;
      }
      if (r < 20 && g < 20 && b < 20) {
        under++;
      }
    }
    let sum: number = 0;
    let sumsq: number = 0;
    let n: number = 0;
    for (let y = 1; y < h - 1; y++) {
      for (let x = 1; x < w - 1; x++) {
        const idx: number = y * w + x;
        const lap: number = 4 * gray[idx] - gray[idx - 1] - gray[idx + 1] - gray[idx - w] - gray[idx + w];
        sum += lap;
        sumsq += lap * lap;
        n++;
      }
    }
    const mean: number = sum / n;
    return { sharp: sumsq / n - mean * mean, over: over / (w * h), under: under / (w * h) };
  }

  private async sampleFrame(generator: media.AVImageGenerator, timeUs: number): Promise<SharpMetrics | undefined> {
    try {
      const pm: image.PixelMap = await generator.fetchFrameByTime(
        timeUs,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_NEXT_SYNC,
        { width: 320, height: 180 });
      const info: image.ImageInfo = await pm.getImageInfo();
      const w: number = info.size.width;
      const h: number = info.size.height;
      const buffer = new ArrayBuffer(w * h * 4);
      await pm.readPixelsToBuffer(buffer);
      const m: SharpMetrics = this.metrics(buffer, w, h);
      pm.release();
      return m;
    } catch (e) {
      return undefined;
    }
  }

  private medianOf(values: number[]): number {
    const sorted: number[] = values.slice();
    sorted.sort((a: number, b: number) => a - b);
    return sorted[Math.floor(sorted.length / 2)];
  }

  private async analyze(path: string, durationSec: number): Promise<QcStat> {
    if (durationSec < 1.2) {
      throw new Error('录制太短，至少绕拍 2 秒');
    }
    const generator: media.AVImageGenerator = await media.createAVImageGenerator();
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const stat = fs.statSync(file.fd);
    generator.fdSrc = { fd: file.fd, offset: 0, length: stat.size };

    const stats: SharpMetrics[] = [];
    const times: number[] = [];

    // 第一轮：整段均分 10 帧
    const coarseStart: number = 0.4;
    const coarseEnd: number = Math.max(coarseStart, durationSec - 0.6);
    for (let i = 0; i < 10; i++) {
      const t: number = coarseStart + (coarseEnd - coarseStart) * i / 9;
      const m: SharpMetrics | undefined = await this.sampleFrame(generator, Math.floor(t * 1000000));
      if (m !== undefined) {
        stats.push(m);
        times.push(t);
      }
    }
    if (stats.length === 0) {
      generator.release();
      fs.closeSync(file);
      throw new Error('抽帧失败');
    }

    // 第二轮：只有可疑（最糊帧低于阈值，或中位数偏低）才在最糊点 ±1s 内补 5 帧
    let worstIndex: number = 0;
    for (let i = 1; i < stats.length; i++) {
      if (stats[i].sharp < stats[worstIndex].sharp) {
        worstIndex = i;
      }
    }
    const coarseMedian: number = this.medianOf(stats.map((s: SharpMetrics) => s.sharp));
    const needRefine: boolean = stats[worstIndex].sharp < 40 || coarseMedian < 60;
    if (needRefine) {
      const center: number = times[worstIndex];
      const span: number = Math.min(1.0, durationSec * 0.15);
      for (let k = 0; k < 5; k++) {
        const t: number = center - span + (2 * span) * k / 4;
        if (t < 0.2 || t > durationSec - 0.2) {
          continue;
        }
        const m: SharpMetrics | undefined = await this.sampleFrame(generator, Math.floor(t * 1000000));
        if (m !== undefined) {
          stats.push(m);
          times.push(t);
        }
      }
    }
    generator.release();
    fs.closeSync(file);

    const sharps: number[] = [];
    let maxOver: number = 0;
    let maxUnder: number = 0;
    for (let i = 0; i < stats.length; i++) {
      sharps.push(stats[i].sharp);
      if (stats[i].over > maxOver) {
        maxOver = stats[i].over;
      }
      if (stats[i].under > maxUnder) {
        maxUnder = stats[i].under;
      }
    }
    const median: number = this.medianOf(sharps);
    let worst: number = 0;
    for (let i = 1; i < sharps.length; i++) {
      if (sharps[i] < sharps[worst]) {
        worst = i;
      }
    }
    const worstSecond: number = times[worst];
    let message: string = '';
    if (median < 40) {
      message = `第 ${worstSecond.toFixed(1)}s 附近画面偏糊，建议重拍`;
    } else if (maxOver >= 0.02) {
      message = '画面过曝，换个光线位置再拍';
    } else if (maxUnder >= 0.05) {
      message = '画面偏暗，补一点光';
    }
    const pass: boolean = median >= 40 && maxOver < 0.02 && maxUnder < 0.05;
    return {
      pass: pass,
      median: median,
      worstSecond: worstSecond,
      over: maxOver,
      under: maxUnder,
      message: message,
      frames: sharps.length
    };
  }

  private async saveCardFrame(): Promise<void> {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const generator: media.AVImageGenerator = await media.createAVImageGenerator();
      const file = fs.openSync(this.videoPath, fs.OpenMode.READ_ONLY);
      const stat = fs.statSync(file.fd);
      generator.fdSrc = { fd: file.fd, offset: 0, length: stat.size };
      const pm: image.PixelMap = await generator.fetchFrameByTime(
        200000,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_NEXT_SYNC,
        { width: 1280, height: 720 });
      const packer: image.ImagePacker = image.createImagePacker();
      const data: ArrayBuffer = await packer.packing(pm, { format: 'image/jpeg', quality: 90 });
      const path: string = ctx.cacheDir + '/capture_card.jpg';
      const out = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(out.fd, data);
      fs.closeSync(out);
      this.cardPath = path;
      packer.release();
      pm.release();
      generator.release();
      fs.closeSync(file);
    } catch (e) {
    }
  }

  private async runQc(durationSec: number): Promise<void> {
    this.qcState = 'analyzing';
    try {
      const result: QcStat = await this.analyze(this.videoPath, durationSec);
      this.qcMedian = result.median;
      this.qcWorst = result.worstSecond;
      this.qcOver = result.over;
      this.qcUnder = result.under;
      this.qcFrames = result.frames;
      this.qcState = result.pass ? 'pass' : 'fail';
      this.qcMsg = result.pass ? `通过 · 中位锐度 ${result.median.toFixed(0)}` : result.message;
      await this.saveCardFrame();
    } catch (e) {
      this.qcState = 'fail';
      this.qcMsg = '质检失败：' + (e as Error).message;
    }
  }

  private next(): void {
    const params: CaptureRouteParams = {
      videoPath: this.videoPath,
      cardPath: this.cardPath,
      pieceId: this.pieceId,
      mode: this.mode,
      scaleSource: this.mode === 'quick' ? 'none' : this.scaleSource,
      scaleValue: this.mode === 'fine' && this.scaleSource === 'caliper' ? Number.parseFloat(this.chordMm) : 0,
      reference: this.reference
    };
    router.pushUrl({ url: 'pages/JobPage', params: params });
  }

  private async releaseCamera(): Promise<void> {
    const session = this.session;
    const preview = this.previewOutput;
    const input = this.cameraInput;
    this.session = undefined;
    this.previewOutput = undefined;
    this.cameraInput = undefined;
    this.cameraReady = false;
    if (session !== undefined) {
      try {
        await session.stop();
      } catch (e) {
      }
      try {
        await session.release();
      } catch (e) {
      }
    }
    if (preview !== undefined) {
      try {
        preview.release();
      } catch (e) {
      }
    }
    if (input !== undefined) {
      try {
        await input.close();
      } catch (e) {
      }
    }
  }

  build() {
    Column() {
      this.headerView()
      Scroll() {
        Column({ space: 12 }) {
          this.infoCard()
          this.previewCard()
          this.qcCard()
          this.actionBar()
        }
        .width('100%')
        .padding({ bottom: 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 14, right: 14, top: 8 })
    .backgroundColor('#F5F6F8')
  }

  @Builder
  headerView() {
    Row({ space: 6 }) {
      Text('‹')
        .fontSize(26)
        .fontColor('#1B1F26')
        .width(24)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          router.back();
        })
      Text('采集碎片')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1B1F26')
      Blank()
      Text(this.cameraReady ? '相机就绪' : '相机未就绪')
        .fontSize(11)
        .fontColor(this.cameraReady ? '#2E9E6B' : '#C98A00')
    }
    .width('100%')
    .height(52)
  }

  @Builder
  infoCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('片号')
          .fontSize(12)
          .fontColor('#8A8F99')
          .width(52)
        TextInput({ text: this.pieceId })
          .fontSize(12)
          .height(34)
          .layoutWeight(1)
          .backgroundColor('#F5F6F8')
          .borderRadius(8)
          .onChange((v: string) => {
            this.pieceId = v;
          })
      }
      .width('100%')

      Row({ space: 8 }) {
        Text('模式')
          .fontSize(12)
          .fontColor('#8A8F99')
          .width(52)
        this.modeChip('快速（零门槛）', 'quick')
        this.modeChip('精细（可换算 mm）', 'fine')
        Blank()
      }
      .width('100%')

      if (this.mode === 'fine') {
        Row({ space: 8 }) {
          Text('尺度')
            .fontSize(12)
            .fontColor('#8A8F99')
            .width(52)
          this.scaleChip('基准卡', 'aruco')
          this.scaleChip('参照物', 'reference')
          this.scaleChip('输入尺寸', 'caliper')
          Blank()
        }
        .width('100%')

        if (this.scaleSource === 'reference') {
          Row({ space: 8 }) {
            Text('参照')
              .fontSize(12)
              .fontColor('#8A8F99')
              .width(52)
            this.refChip('A4 纸', 'A4')
            this.refChip('银行卡', 'CARD')
            this.refChip('一元硬币', 'COIN')
            Blank()
          }
          .width('100%')
        }

        if (this.scaleSource === 'caliper') {
          Row({ space: 8 }) {
            Text('最长边')
              .fontSize(12)
              .fontColor('#8A8F99')
              .width(52)
            TextInput({ text: this.chordMm, placeholder: 'mm' })
              .fontSize(12)
              .height(34)
              .width(100)
              .type(InputType.Number)
              .backgroundColor('#F5F6F8')
              .borderRadius(8)
              .onChange((v: string) => {
                this.chordMm = v;
              })
            Text('mm（卡尺实测）')
              .fontSize(11)
              .fontColor('#8A8F99')
            Blank()
          }
          .width('100%')
        }
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  modeChip(label: string, value: string) {
    Text(label)
      .fontSize(11)
      .fontColor(this.mode === value ? '#FFFFFF' : '#5B6270')
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(12)
      .backgroundColor(this.mode === value ? '#4C8DFF' : '#EEF0F3')
      .onClick(() => {
        this.mode = value;
      })
  }

  @Builder
  scaleChip(label: string, value: string) {
    Text(label)
      .fontSize(11)
      .fontColor(this.scaleSource === value ? '#FFFFFF' : '#5B6270')
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(12)
      .backgroundColor(this.scaleSource === value ? '#2E9E6B' : '#EEF0F3')
      .onClick(() => {
        this.scaleSource = value;
      })
  }

  @Builder
  refChip(label: string, value: string) {
    Text(label)
      .fontSize(11)
      .fontColor(this.reference === value ? '#FFFFFF' : '#5B6270')
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(12)
      .backgroundColor(this.reference === value ? '#C98A00' : '#EEF0F3')
      .onClick(() => {
        this.reference = value;
      })
  }

  @Builder
  previewCard() {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.Center }) {
        XComponent({ id: 'capture_preview', type: XComponentType.SURFACE, controller: this.xController })
          .width('100%')
          .height('100%')
          .onLoad(() => {
            this.surfaceId = this.xController.getXComponentSurfaceId();
            this.initCamera();
          })
        if (this.cameraReady) {
          Column()
            .width('90%')
            .height('70%')
            .border({ width: 1, color: '#FFFFFFAA', style: BorderStyle.Dashed })
            .borderRadius(8)
          if (this.recording) {
            Row({ space: 6 }) {
              Text('●')
                .fontSize(12)
                .fontColor('#FF4D4F')
              Text(`${this.elapsed.toFixed(1)}s`)
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
            }
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(12)
            .backgroundColor('#99000000')
            .position({ x: 12, y: 12 })
          }
        } else {
          Column({ space: 6 }) {
            Text(this.cameraMsg)
              .fontSize(12)
              .fontColor('#8A8F99')
            Text('让碎片始终在虚线框内，绕行半圈到一圈')
              .fontSize(10)
              .fontColor('#B9BEC7')
          }
          .padding(16)
        }
      }
      .width('100%')
      .height(300)
      .borderRadius(12)
      .clip(true)
      .backgroundColor('#E9ECF2')

      Text(this.mode === 'quick'
        ? '快速模式：不需要摆放基准卡，直接绕拍；板端按无尺度（相似变换）匹配'
        : '精细模式：' + (this.scaleSource === 'aruco' ? '四角基准卡保持在画面内' :
          this.scaleSource === 'reference' ? '把参照物和碎片放在同一画面里' : '按你输入的尺寸换算成毫米'))
        .fontSize(10)
        .fontColor('#8A8F99')
    }
    .width('100%')
    .padding(12)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  qcCard() {
    Column({ space: 8 }) {
      Row() {
        Text('录制质检')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Blank()
        if (this.qcState === 'analyzing') {
          Text('分析中…')
            .fontSize(11)
            .fontColor('#C98A00')
        } else if (this.qcState === 'pass') {
          Text('通过')
            .fontSize(11)
            .fontColor('#2E9E6B')
        } else if (this.qcState === 'fail') {
          Text('未通过')
            .fontSize(11)
            .fontColor('#C0392B')
        } else {
          Text('等待录制')
            .fontSize(11)
            .fontColor('#8A8F99')
        }
      }
      .width('100%')

      if (this.qcState === 'pass' || this.qcState === 'fail') {
        Text(this.qcMsg)
          .fontSize(12)
          .fontColor(this.qcState === 'pass' ? '#2E9E6B' : '#C0392B')
        Row({ space: 14 }) {
          Text(`共 ${this.qcFrames} 帧`)
            .fontSize(10)
            .fontColor('#8A8F99')
          Text(`中位锐度 ${this.qcMedian.toFixed(0)}`)
            .fontSize(10)
            .fontColor('#8A8F99')
          Text(`最糊 ${this.qcWorst.toFixed(1)}s`)
            .fontSize(10)
            .fontColor('#8A8F99')
          Text(`过曝 ${(this.qcOver * 100).toFixed(1)}%`)
            .fontSize(10)
            .fontColor('#8A8F99')
          Text(`欠曝 ${(this.qcUnder * 100).toFixed(1)}%`)
            .fontSize(10)
            .fontColor('#8A8F99')
        }
        .width('100%')
      } else {
        Text('先均匀抽 10 帧；可疑时在最糊区间补 5 帧，中位数不合格才拦截')
          .fontSize(10)
          .fontColor('#B9BEC7')
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actionBar() {
    Column({ space: 8 }) {
      if (this.recording) {
        Button('停止录制')
          .width('100%')
          .height(44)
          .fontSize(15)
          .backgroundColor('#C0392B')
          .fontColor('#FFFFFF')
          .onClick(() => {
            this.stopRecording();
          })
      } else if (!this.hasVideo) {
        Button(this.cameraReady ? '开始录制（手动停止）' : '相机未就绪')
          .width('100%')
          .height(44)
          .fontSize(15)
          .backgroundColor('#4C8DFF')
          .fontColor('#FFFFFF')
          .enabled(this.cameraReady)
          .onClick(() => {
            this.startRecording();
          })
      } else {
        Row({ space: 10 }) {
          Button('重拍')
            .layoutWeight(1)
            .height(44)
            .fontSize(15)
            .backgroundColor('#FFFFFF')
            .fontColor('#5B6270')
            .onClick(() => {
              this.hasVideo = false;
              this.qcState = 'idle';
              this.qcMsg = '';
            })
          Button(this.qcState === 'pass' ? '下一步：任务流' : '仍然继续')
            .layoutWeight(2)
            .height(44)
            .fontSize(15)
            .backgroundColor(this.qcState === 'pass' ? '#2E9E6B' : '#C98A00')
            .fontColor('#FFFFFF')
            .onClick(() => {
              this.next();
            })
        }
        .width('100%')
      }

      Button('没有相机？用占位素材继续')
        .width('100%')
        .height(36)
        .fontSize(12)
        .backgroundColor('#F0F1F4')
        .fontColor('#5B6270')
        .onClick(() => {
          const params: CaptureRouteParams = {
            videoPath: '',
            cardPath: '',
            pieceId: this.pieceId,
            mode: this.mode,
            scaleSource: this.mode === 'quick' ? 'none' : this.scaleSource,
            scaleValue: 0,
            reference: this.reference
          };
          router.pushUrl({ url: 'pages/JobPage', params: params });
        })
    }
    .width('100%')
  }
}
