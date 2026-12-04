/** 人工处理记录：接受 / 否决，写入本地后可用于 CSV 导出 */

export interface DecisionRecord {
  piece_id: string;
  candidate_id: string;
  action: string;      // ACCEPT | VETO
  reason: string;
  score: number;
  time: string;        // YYYY-MM-DD HH:mm:ss
}

export interface RecordStats {
  total: number;
  accept: number;
  veto: number;
  today: number;
}

export interface ReasonCount {
  reason: string;
  count: number;
}

export interface PieceStat {
  piece_id: string;
  total: number;
  lastTime: string;
}
