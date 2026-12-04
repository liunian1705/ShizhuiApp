/** 演示数据里的碎片清单（rawfile/mock/pieces.json） */

export interface PieceInfo {
  id: string;
  name: string;
  candidates: number;
  demo?: string;    // 自定义碎片关联的演示数据（P03/P07/P01）
  custom?: boolean;
  created?: string; // 自定义碎片的创建日期 YYYY-MM-DD
}

export interface PiecesFile {
  pieces: PieceInfo[];
}
