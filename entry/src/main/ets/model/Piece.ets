/** 演示数据里的碎片清单（rawfile/mock/pieces.json） */

export interface PieceInfo {
  id: string;
  name: string;
  candidates: number;
}

export interface PiecesFile {
  pieces: PieceInfo[];
}
