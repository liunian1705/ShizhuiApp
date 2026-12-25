/**
 * 我的数据库（方案 B）：在板端建立/命名自己的碎片库，并预先导入多个 .glb 碎片模型。
 * 板端开始分析前，任务页可选择“库内比对”，拍 1 个新碎片去匹配所选库。
 */
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { LibraryApi, LibraryInfo, LibraryPiece } from '../common/LibraryApi';
import { DEFAULT_BOARD_URL } from '../common/MatchApi';
import { normalizeBoardUrl } from '../common/BoardUrl';

interface LibraryParams {
  baseUrl?: string;
}

@Entry
@Component
struct LibraryPage {
  @State boardUrl: string = DEFAULT_BOARD_URL;
  @State libraries: LibraryInfo[] = [];
  @State loading: boolean = false;
  @State busy: boolean = false;
  @State importStatus: string = '';
  @State newName: string = '';
  @State renamingId: string = '';
  @State renameText: string = '';
  @State errorText: string = '';

  aboutToAppear(): void {
    const params: LibraryParams = router.getParams() as LibraryParams;
    let hasParam: boolean = false;
    if (params !== undefined && params !== null && params.baseUrl !== undefined && params.baseUrl.length > 0) {
      this.boardUrl = normalizeBoardUrl(params.baseUrl);
      hasParam = true;
    }
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx !== undefined && !hasParam) {
      try {
        const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: 'shizhui_cfg' });
        const v: string = store.getSync('board_url', DEFAULT_BOARD_URL) as string;
        if (v !== undefined && v.length > 0) {
          this.boardUrl = normalizeBoardUrl(v);
        }
      } catch (e) {
      }
    }
    this.loadLibraries();
  }

  private hostContext(): common.Context | undefined {
    return this.getUIContext().getHostContext();
  }

  private saveUrl(): void {
    this.boardUrl = normalizeBoardUrl(this.boardUrl);
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: 'shizhui_cfg' });
      store.putSync('board_url', this.boardUrl);
      store.flush().catch(() => {
      });
    } catch (e) {
    }
  }

  private async loadLibraries(): Promise<void> {
    if (this.loading) {
      return;
    }
    this.loading = true;
    this.errorText = '';
    try {
      this.libraries = await LibraryApi.list(this.boardUrl);
    } catch (e) {
      this.errorText = '读取数据库失败：' + (e as Error).message;
    }
    this.loading = false;
  }

  private async createLibrary(): Promise<void> {
    const name: string = this.newName.trim();
    if (name.length === 0) {
      promptAction.showToast({ message: '请先输入数据库名称', duration: 2000 });
      return;
    }
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await LibraryApi.create(this.boardUrl, name);
      this.newName = '';
      promptAction.showToast({ message: `已创建数据库「${name}」`, duration: 2000 });
      await this.loadLibraries();
    } catch (e) {
      promptAction.showToast({ message: '创建失败：' + (e as Error).message, duration: 3000 });
    }
    this.busy = false;
  }

  private async renameLibrary(id: string): Promise<void> {
    const name: string = this.renameText.trim();
    if (name.length === 0) {
      promptAction.showToast({ message: '名称不能为空', duration: 2000 });
      return;
    }
    this.busy = true;
    try {
      await LibraryApi.rename(this.boardUrl, id, name);
      this.renamingId = '';
      this.renameText = '';
      await this.loadLibraries();
    } catch (e) {
      promptAction.showToast({ message: '重命名失败：' + (e as Error).message, duration: 3000 });
    }
    this.busy = false;
  }

  private confirmDeleteLibrary(lib: LibraryInfo): void {
    AlertDialog.show({
      title: '删除数据库',
      message: `确定删除「${lib.name}」及其 ${lib.piece_count === undefined ? 0 : lib.piece_count} 个碎片模型？`,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#C0392B',
        action: () => {
          this.deleteLibrary(lib.id);
        }
      }
    });
  }

  private async deleteLibrary(id: string): Promise<void> {
    this.busy = true;
    try {
      await LibraryApi.remove(this.boardUrl, id);
      await this.loadLibraries();
      promptAction.showToast({ message: '数据库已删除', duration: 2000 });
    } catch (e) {
      promptAction.showToast({ message: '删除失败：' + (e as Error).message, duration: 3000 });
    }
    this.busy = false;
  }

  private confirmRemovePiece(libId: string, piece: LibraryPiece): void {
    AlertDialog.show({
      title: '移除碎片',
      message: `从数据库中移除 ${piece.piece_id} ${piece.name}？`,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '移除',
        fontColor: '#C0392B',
        action: () => {
          this.removePiece(libId, piece.piece_id);
        }
      }
    });
  }

  private async removePiece(libId: string, pieceId: string): Promise<void> {
    this.busy = true;
    try {
      await LibraryApi.removePiece(this.boardUrl, libId, pieceId);
      await this.loadLibraries();
    } catch (e) {
      promptAction.showToast({ message: '移除失败：' + (e as Error).message, duration: 3000 });
    }
    this.busy = false;
  }

  private sanitizePieceId(rawName: string, index: number): string {
    const dot: number = rawName.lastIndexOf('.');
    let base: string = dot > 0 ? rawName.substring(0, dot) : rawName;
    let out: string = '';
    for (let i = 0; i < base.length; i++) {
      const ch: string = base.charAt(i);
      const code: number = base.charCodeAt(i);
      if ((code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122) ||
        ch === '_' || ch === '-') {
        out += ch.toUpperCase();
      }
    }
    if (out.length === 0) {
      out = 'M' + Date.now().toString() + '_' + index;
    }
    if (out.length > 32) {
      out = out.substring(0, 32);
    }
    return out;
  }

  private baseNameOf(uri: string): string {
    let raw: string = uri;
    const idx: number = raw.lastIndexOf('/');
    if (idx >= 0) {
      raw = raw.substring(idx + 1);
    }
    try {
      raw = decodeURIComponent(raw);
    } catch (e) {
    }
    return raw;
  }

  private copyTo(srcUri: string, dest: string): void {
    const src = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
    const stat = fs.statSync(src.fd);
    const buffer = new ArrayBuffer(stat.size);
    fs.readSync(src.fd, buffer);
    fs.closeSync(src);
    const dst = fs.openSync(dest, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(dst.fd, buffer);
    fs.closeSync(dst);
  }

  private async importModels(lib: LibraryInfo): Promise<void> {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    if (this.busy) {
      return;
    }
    try {
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 10;
      options.fileSuffixFilters = ['.glb'];
      const documentPicker = new picker.DocumentViewPicker(ctx);
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return;
      }
      this.busy = true;
      let okCount: number = 0;
      for (let i = 0; i < uris.length; i++) {
        const fileName: string = this.baseNameOf(uris[i]);
        const pieceId: string = this.sanitizePieceId(fileName, i);
        this.importStatus = `正在导入 ${i + 1}/${uris.length}：${fileName}`;
        const dest: string = ctx.cacheDir + '/import_' + i + '_' + pieceId + '.glb';
        try {
          this.copyTo(uris[i], dest);
          await LibraryApi.uploadPiece(this.boardUrl, lib.id, dest, pieceId, fileName);
          okCount++;
        } catch (e) {
          promptAction.showToast({ message: `${fileName} 导入失败：${(e as Error).message}`, duration: 3000 });
        }
      }
      this.importStatus = '';
      promptAction.showToast({ message: `成功导入 ${okCount}/${uris.length} 个模型`, duration: 2500 });
      await this.loadLibraries();
    } catch (e) {
      this.importStatus = '';
      promptAction.showToast({ message: '选择文件失败：' + (e as Error).message, duration: 3000 });
    }
    this.busy = false;
  }

  build() {
    Column() {
      this.headerView()
      Scroll() {
        Column({ space: 12 }) {
          this.boardCard()
          this.createCard()
          if (this.errorText.length > 0) {
            this.errorCard()
          }
          if (this.loading && this.libraries.length === 0) {
            Text('正在读取数据库…')
              .fontSize(12)
              .fontColor('#8A8F99')
              .padding(16)
          } else if (this.libraries.length === 0) {
            Text('还没有数据库。输入名称新建一个，再导入多个碎片 .glb 模型。')
              .fontSize(12)
              .fontColor('#8A8F99')
              .padding(16)
          } else {
            ForEach(this.libraries, (lib: LibraryInfo) => {
              this.libraryCard(lib)
            }, (lib: LibraryInfo) => lib.id)
          }
          Text('模型保存在板端数据库，手机每次只拍一个新碎片去库内比对；演示服务把数据库存在电脑 tools/mock-libraries/ 中。')
            .fontSize(10)
            .fontColor('#B9BEC7')
            .width('100%')
            .padding({ left: 4, right: 4, bottom: 20 })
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
      Text('我的数据库')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1B1F26')
      Blank()
      Text(this.busy ? '处理中' : '就绪')
        .fontSize(11)
        .fontColor(this.busy ? '#4C8DFF' : '#8A8F99')
    }
    .width('100%')
    .height(52)
  }

  @Builder
  boardCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('板端地址')
          .fontSize(12)
          .fontColor('#8A8F99')
          .width(56)
        TextInput({ text: this.boardUrl })
          .fontSize(12)
          .height(34)
          .layoutWeight(1)
          .backgroundColor('#F5F6F8')
          .borderRadius(8)
          .onChange((v: string) => {
            this.boardUrl = v;
          })
          .onBlur(() => {
            this.saveUrl();
          })
        Button(this.loading ? '读取中' : '刷新')
          .fontSize(12)
          .height(34)
          .padding({ left: 12, right: 12 })
          .backgroundColor('#EEF3FF')
          .fontColor('#2C62C4')
          .enabled(!this.loading)
          .onClick(() => {
            this.loadLibraries();
          })
      }
      .width('100%')
      if (this.importStatus.length > 0) {
        Text(this.importStatus)
          .fontSize(11)
          .fontColor('#2C62C4')
          .width('100%')
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
  }

  @Builder
  createCard() {
    Column({ space: 8 }) {
      Text('新建数据库')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor('#1B1F26')
      Row({ space: 8 }) {
        TextInput({ text: this.newName, placeholder: '例如：二号坑陶片库' })
          .fontSize(12)
          .height(36)
          .layoutWeight(1)
          .backgroundColor('#F5F6F8')
          .borderRadius(8)
          .onChange((v: string) => {
            this.newName = v;
          })
        Button('新建')
          .fontSize(12)
          .height(36)
          .padding({ left: 14, right: 14 })
          .backgroundColor('#4C8DFF')
          .fontColor('#FFFFFF')
          .enabled(!this.busy)
          .onClick(() => {
            this.createLibrary();
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  errorCard() {
    Text(this.errorText)
      .fontSize(11)
      .fontColor('#C0392B')
      .width('100%')
      .padding(12)
      .borderRadius(10)
      .backgroundColor('#FDECEC')
  }

  @Builder
  libraryCard(lib: LibraryInfo) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(lib.name)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1B1F26')
          .layoutWeight(1)
        Text(`${lib.piece_count === undefined ? 0 : lib.piece_count} 片`)
          .fontSize(11)
          .fontColor('#8A8F99')
      }
      .width('100%')

      if (this.renamingId === lib.id) {
        Row({ space: 8 }) {
          TextInput({ text: this.renameText, placeholder: '新的数据库名称' })
            .fontSize(12)
            .height(34)
            .layoutWeight(1)
            .backgroundColor('#F5F6F8')
            .borderRadius(8)
            .onChange((v: string) => {
              this.renameText = v;
            })
          Button('保存')
            .fontSize(12)
            .height(34)
            .backgroundColor('#4C8DFF')
            .fontColor('#FFFFFF')
            .onClick(() => {
              this.renameLibrary(lib.id);
            })
          Button('取消')
            .fontSize(12)
            .height(34)
            .backgroundColor('#F0F1F4')
            .fontColor('#5B6270')
            .onClick(() => {
              this.renamingId = '';
            })
        }
        .width('100%')
      } else {
        Row({ space: 8 }) {
          Button('导入模型')
            .fontSize(12)
            .height(32)
            .layoutWeight(1)
            .backgroundColor('#E8F6EF')
            .fontColor('#2E9E6B')
            .enabled(!this.busy)
            .onClick(() => {
              this.importModels(lib);
            })
          Button('重命名')
            .fontSize(12)
            .height(32)
            .backgroundColor('#EEF3FF')
            .fontColor('#2C62C4')
            .enabled(!this.busy)
            .onClick(() => {
              this.renamingId = lib.id;
              this.renameText = lib.name;
            })
          Button('删除')
            .fontSize(12)
            .height(32)
            .backgroundColor('#FDECEC')
            .fontColor('#C0392B')
            .enabled(!this.busy)
            .onClick(() => {
              this.confirmDeleteLibrary(lib);
            })
        }
        .width('100%')
      }

      Divider().color('#F0F1F4')
      if (lib.pieces === undefined || lib.pieces.length === 0) {
        Text('库为空：点「导入模型」添加多个 .glb 碎片模型')
          .fontSize(11)
          .fontColor('#8A8F99')
          .width('100%')
      } else {
        ForEach(lib.pieces, (piece: LibraryPiece) => {
          Row({ space: 8 }) {
            Text(piece.piece_id)
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor('#4C8DFF')
              .width(58)
            Column({ space: 1 }) {
              Text(piece.name)
                .fontSize(12)
                .fontColor('#1B1F26')
              Text((piece.origin === 'builtin' ? '内置示例' : '已导入') +
                (piece.size !== undefined && piece.size > 0 ? ` · ${(piece.size / 1024).toFixed(0)} KB` : ''))
                .fontSize(10)
                .fontColor('#8A8F99')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text('移除')
              .fontSize(11)
              .fontColor('#C0392B')
              .padding({ left: 6, right: 2, top: 4, bottom: 4 })
              .onClick(() => {
                this.confirmRemovePiece(lib.id, piece);
              })
          }
          .width('100%')
        }, (piece: LibraryPiece) => lib.id + piece.piece_id)
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }
}
