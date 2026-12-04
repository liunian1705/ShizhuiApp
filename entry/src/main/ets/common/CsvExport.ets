/**
 * CSV 导出：字段与指南 7.5 / 9.6 一致
 * piece_id,candidate_id,action,reason,score,time
 */
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { DecisionRecord } from '../model/Records';

export class CsvExport {
  static build(records: DecisionRecord[]): string {
    const lines: string[] = ['piece_id,candidate_id,action,reason,score,time'];
    for (let i = 0; i < records.length; i++) {
      const r: DecisionRecord = records[i];
      lines.push(`${r.piece_id},${r.candidate_id},${r.action},${CsvExport.escape(r.reason)},${r.score.toFixed(3)},${r.time}`);
    }
    // 带 BOM，Excel 打开中文不乱码
    return '\uFEFF' + lines.join('\r\n') + '\r\n';
  }

  static escape(value: string): string {
    if (value.includes(',') || value.includes('"') || value.includes('\n')) {
      return '"' + value.replaceAll('"', '""') + '"';
    }
    return value;
  }

  /** 弹出系统保存框，把 CSV 写到用户选择的位置；返回 uri，取消则返回空串 */
  static async save(ctx: common.Context, content: string, fileName: string): Promise<string> {
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [fileName];
    options.fileSuffixChoices = ['.csv'];
    const documentPicker = new picker.DocumentViewPicker(ctx);
    const uris: string[] = await documentPicker.save(options);
    if (uris.length === 0) {
      return '';
    }
    const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, content);
    fs.closeSync(file);
    return uris[0];
  }
}
