/**
 * 数据契约：严格对齐《文物碎片缀合_项目实施指南》附录 B 的 candidates.json
 * 字段名一个都不能改 —— 板端返回什么，这里就是什么。
 * 单位：rmse_mm 用 mm（与指南 2.2「单位统一 mm」一致）。
 */

export interface CandidateItem {
  rank: number;
  piece_id: string;
  score: number;
  shape: number;
  pattern: number | null;
  text: number | null;
  rmse_mm: number;
  contact_ratio: number;
  section_img: string;
}

export interface MatchResult {
  piece_id: string;
  generated_at: string;
  elapsed_ms: number;
  candidates: CandidateItem[];
}

/** 否决理由：指南 7.5 人在回路要求，四选一，不许自由发挥 */
export const VETO_REASONS: string[] = ['断口不符', '纹饰不符', '已知非同坑', '其他'];

/** 指南 7.5：置信度 < 0.5 必须显式提示「建议人工复核」，而不是照样排序 */
export const LOW_CONFIDENCE: number = 0.5;

/**
 * 综合分显示：0.871 -> "87.1%"
 * 指南 9.2 原文「分数条数值须与 JSON 一致，不许四舍五入过头」→ 保留一位小数
 */
export function formatScore(v: number): string {
  return (v * 100).toFixed(1) + '%';
}

/** 分项分显示：0.9 -> "0.90"；null/缺失 -> "—"（形/纹/文 三证里，某一证可能没有） */
export function formatSub(v: number | null | undefined): string {
  if (v === null || v === undefined) {
    return '—';
  }
  return v.toFixed(2);
}

/** RMSE 显示：0.31 -> "0.31mm" */
export function formatRmse(v: number): string {
  return v.toFixed(2) + 'mm';
}
