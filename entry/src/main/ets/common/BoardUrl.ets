/**
 * 板端地址工具：把用户输入的空格、缺少协议、末尾斜杠统一处理掉。
 * 所有页面和请求都先调用 normalizeBoardUrl，避免 "10.0.0.5:8080/" 这类输入
 * 拼出 "//quality" 或非法 URL 导致连接失败。
 */
export function normalizeBoardUrl(raw: string | undefined): string {
  if (raw === undefined || raw === null) {
    return '';
  }
  let url: string = raw.trim();
  if (url.length === 0) {
    return '';
  }
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    url = 'http://' + url;
  }
  while (url.endsWith('/')) {
    url = url.substring(0, url.length - 1);
  }
  return url;
}

/** 是否还是默认示例地址（要求用户改成实际局域网 IP） */
export function isExampleBoardUrl(url: string): boolean {
  return normalizeBoardUrl(url) === 'http://192.168.1.100:8080';
}
