/**
 * 拾缀 · 电脑端演示数据服务
 *
 * 作用：没有 RK3588 板子时，用电脑冒充板端，让手机 App 走真实的 HTTP 链路，
 *      同时在电脑浏览器里展示同一份候选数据（答辩时投大屏）。
 *
 * 用法：
 *   node tools/mock-server.js            # 默认 8080 端口
 *   node tools/mock-server.js 9000       # 指定端口
 *
 * 手机 App 里填：http://<本机局域网IP>:8080
 * 电脑浏览器打开：http://localhost:8080
 * 大屏 3D 拼合预览：http://localhost:8080/3d
 * 大屏实时监测：http://localhost:8080/live
 */
'use strict';

const http = require('http');
const fs = require('fs');
const path = require('path');
const os = require('os');
const { spawnSync } = require('child_process');

const ROOT = path.join(__dirname, '..');
const MOCK_DIR = path.join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile', 'mock');
const SECTION_DIR = path.join(MOCK_DIR, 'sections');
const REPORT_DIR = path.join(__dirname, 'mock-reports');
const REPORT_PY = path.join(__dirname, 'report', 'report_pdf.py');
const WEB_DIR = path.join(__dirname, 'web');
const VENDOR_DIR = path.join(WEB_DIR, 'vendor');
const MODELS_DIR = path.join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile', 'models');
const AUDIO_DIR = path.join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile', 'audio');
const PYTHON = process.env.PYTHON || 'python';
const PORT = Number(process.argv[2] || process.env.PORT || 8080);

function readJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function loadPieces() {
  try {
    return readJson(path.join(MOCK_DIR, 'pieces.json')).pieces || [];
  } catch (e) {
    return [];
  }
}

function loadCandidates(pieceId) {
  try {
    return readJson(path.join(MOCK_DIR, `candidates_${pieceId}.json`));
  } catch (e) {
    return null;
  }
}

function state() {
  const pieces = loadPieces().map(function (p) {
    const data = loadCandidates(p.id);
    return {
      id: p.id,
      name: p.name,
      candidates: data ? data.candidates : [],
      generated_at: data ? data.generated_at : '',
      elapsed_ms: data ? data.elapsed_ms : 0,
      notice: data ? (data.model_notice || '') : ''
    };
  });
  return { pieces: pieces, server_time: new Date().toISOString() };
}

/* ======================= 实时监测（板端状态推送） ======================= */
// 本服务在演示里扮演「板端」：手机 App 的每个分析请求都算一次板端事件，
// 板端把结果与进度存在这里，电脑端 /live 页面通过 SSE（失败时轮询）实时接收。
// 生产环境把同样的结构放到 RK3588 板端即可，电脑只负责显示，不参与分析。

const STAGE_ORDER = ['quality', 'upload', 'fracture', 'match', 'report'];
const sseClients = new Set();
let liveSeq = 0;
let live = emptyLive();
let liveHistory = [];

function nowIso() {
  return new Date().toISOString();
}

function emptySteps() {
  return {
    quality: { status: 'wait', at: '', data: null },
    upload: { status: 'wait', at: '', data: null },
    fracture: { status: 'wait', at: '', data: null },
    match: { status: 'wait', at: '', data: null },
    report: { status: 'wait', at: '', data: null }
  };
}

function emptyLive() {
  return {
    id: '',
    piece_id: '',
    piece_name: '',
    started_at: '',
    updated_at: '',
    stage: 'idle',
    progress: 0,
    steps: emptySteps(),
    meta: null,
    candidates: [],
    elapsed_ms: 0
  };
}

function beginLive() {
  liveSeq += 1;
  live = emptyLive();
  live.id = 'J' + liveSeq;
  live.started_at = nowIso();
}

function ensureLive(pieceId) {
  if (!live.id) {
    beginLive();
  }
  if (pieceId) {
    setLivePiece(pieceId);
  }
}

function setLivePiece(pieceId) {
  live.piece_id = String(pieceId);
  const found = loadPieces().find(function (p) { return p.id === live.piece_id; });
  if (found) {
    live.piece_name = found.name;
  }
}

function setLiveStep(name, status, data) {
  if (!live.steps[name]) {
    return;
  }
  const step = live.steps[name];
  step.status = status;
  step.at = nowIso();
  if (data !== undefined) {
    step.data = data;
  }
  live.stage = name;
  live.updated_at = nowIso();
  live.progress = STAGE_ORDER.filter(function (k) { return live.steps[k].status === 'ok'; }).length;
}

function livePayload() {
  return { live: live, history: liveHistory.slice(0, 6), server_time: nowIso() };
}

function sendSseEvent(res, payload) {
  try {
    res.write('event: live\ndata: ' + JSON.stringify(payload) + '\n\n');
  } catch (e) {
    /* 连接已断开，交给 close 事件清理 */
  }
}

function broadcastLive() {
  const payload = livePayload();
  sseClients.forEach(function (client) {
    sendSseEvent(client, payload);
  });
}

function parseUploadMeta(buf, contentType) {
  try {
    const m = /boundary=([^;]+)/i.exec(contentType || '');
    if (!m) {
      return null;
    }
    const boundary = m[1].trim().replace(/^"|"$/g, '');
    const raw = buf.toString('latin1');
    const marker = 'name="meta.json"';
    const mi = raw.indexOf(marker);
    if (mi < 0) {
      return null;
    }
    const headEnd = raw.indexOf('\r\n\r\n', mi);
    if (headEnd < 0) {
      return null;
    }
    const partEnd = raw.indexOf('\r\n--' + boundary, headEnd + 4);
    if (partEnd < 0) {
      return null;
    }
    const jsonText = Buffer.from(raw.slice(headEnd + 4, partEnd), 'latin1').toString('utf8');
    return JSON.parse(jsonText);
  } catch (e) {
    return null;
  }
}

function recordHistory() {
  const top = live.candidates && live.candidates[0] ? live.candidates[0] : null;
  const entry = {
    id: live.id,
    piece_id: live.piece_id,
    piece_name: live.piece_name,
    top_piece_id: top ? top.piece_id : '',
    top_score: top ? top.score : 0,
    elapsed_ms: live.elapsed_ms,
    at: nowIso()
  };
  const idx = liveHistory.findIndex(function (h) { return h.id === live.id; });
  if (idx >= 0) {
    liveHistory[idx] = entry;
  } else {
    liveHistory.unshift(entry);
  }
  if (liveHistory.length > 8) {
    liveHistory = liveHistory.slice(0, 8);
  }
}

function esc(s) {
  return String(s).replace(/[&<>"']/g, function (c) {
    return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
  });
}

function pct(v) {
  return (v * 100).toFixed(1) + '%';
}

function dashboardHtml() {
  const data = state();
  const cards = data.pieces.map(function (p) {
    const rows = p.candidates.map(function (c) {
      const img = '/assets/' + c.section_img;
      return [
        '<tr>',
        '<td class="rank">' + c.rank + '</td>',
        '<td><b>' + esc(p.id) + ' × ' + esc(c.piece_id) + '</b> <a class="mini" href="/3d#' + encodeURIComponent(p.id + '-' + c.piece_id) + '" target="_blank">3D 预览</a></td>',
        '<td class="score">' + pct(c.score) + '</td>',
        '<td class="bars">',
        bar('形', c.shape, '#4C8DFF'),
        bar('纹', c.pattern, '#34C08A'),
        bar('文', c.text, '#B07CF5'),
        '</td>',
        '<td>' + (c.rmse_mm !== undefined ? c.rmse_mm.toFixed(2) + ' mm' : '—') + '</td>',
        '<td>' + (c.contact_ratio !== undefined ? c.contact_ratio.toFixed(2) : '—') + '</td>',
        '<td><img class="section" src="' + img + '" alt="section"></td>',
        '</tr>'
      ].join('');
    }).join('');

    return [
      '<section class="card">',
      '<header><h2>' + esc(p.id) + ' <span>' + esc(p.name) + '</span></h2>',
      '<div class="meta">板端耗时 ' + p.elapsed_ms + ' ms · 生成于 ' + esc(p.generated_at) +
        ' · <a href="/report/pdf?piece=' + encodeURIComponent(p.id) + '" target="_blank">报告 PDF</a></div></header>',
      '<table><thead><tr><th>#</th><th>候选</th><th>综合分</th><th>形 / 纹 / 文</th><th>RMSE</th><th>接触</th><th>剖面</th></tr></thead>',
      '<tbody>' + (rows || '<tr><td colspan="7">暂无数据</td></tr>') + '</tbody></table>',
      '</section>'
    ].join('');
  }).join('');

  const ips = lanIps().map(function (ip) { return 'http://' + ip + ':' + PORT; });

  return [
    '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width,initial-scale=1">',
    '<meta http-equiv="refresh" content="5">',
    '<title>拾缀 · 演示数据</title>',
    '<style>',
    'body{margin:0;background:#F5F6F8;color:#1B1F26;font:14px/1.6 "Microsoft YaHei",system-ui,sans-serif}',
    '.wrap{max-width:1100px;margin:0 auto;padding:24px}',
    'h1{font-size:22px;margin:0 0 4px}',
    '.sub{color:#8A8F99;font-size:12px;margin-bottom:16px}',
    '.hint{background:#FFF9E6;border:1px solid #F2DDA4;border-radius:10px;padding:12px 14px;margin-bottom:18px;font-size:13px}',
    '.hint code{background:#fff;border:1px solid #E9ECF2;border-radius:6px;padding:2px 6px}',
    '.card{background:#fff;border-radius:14px;padding:16px;margin-bottom:16px;box-shadow:0 1px 2px rgba(0,0,0,.04)}',
    '.card h2{margin:0;font-size:17px}',
    '.card h2 span{font-size:12px;color:#8A8F99;font-weight:400;margin-left:6px}',
    '.meta{color:#8A8F99;font-size:11px;margin:2px 0 10px}',
    'table{width:100%;border-collapse:collapse;font-size:12px}',
    'th{text-align:left;color:#8A8F99;font-weight:400;border-bottom:1px solid #EEF0F3;padding:6px 4px}',
    'td{border-bottom:1px solid #F5F6F8;padding:8px 4px;vertical-align:middle}',
    '.rank{color:#4C8DFF;font-weight:700}',
    '.score{font-weight:700;font-size:14px}',
    '.bars{min-width:200px}',
    '.bar{display:flex;align-items:center;gap:6px;margin:2px 0}',
    '.bar i{width:12px;color:#8A8F99;font-style:normal}',
    '.bar .track{flex:1;height:6px;background:#EEF0F3;border-radius:3px;overflow:hidden}',
    '.bar .fill{height:6px;border-radius:3px}',
    '.bar em{width:30px;text-align:right;font-style:normal;color:#5B6270}',
    '.section{width:150px;border-radius:6px;display:block}',
    'footer{color:#B9BEC7;font-size:11px;text-align:center;margin:24px 0}',
    '.topbar{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}',
    '.btn3d{display:inline-block;background:#1B2B43;color:#DCEBFF;border:1px solid #35557F;border-radius:9px;padding:8px 14px;font-size:13px;text-decoration:none}',
    '.btn3d:hover{background:#22385A}',
    '.mini{font-size:11px;color:#4C8DFF;text-decoration:none;margin-left:6px}',
    '.mini:hover{text-decoration:underline}',
    '</style></head><body><div class="wrap">',
    '<div class="topbar"><h1>拾缀 · 电脑端演示数据</h1>',
    '<div style="display:flex;gap:8px;flex-wrap:wrap">',
    '<a class="btn3d" href="/live" target="_blank">大屏实时监测 →</a>',
    '<a class="btn3d" href="/3d" target="_blank">大屏 3D 拼合预览 →</a>',
    '</div></div>',
    '<div class="sub">同一份数据同时供手机 App 和本页面使用 · 每 5 秒自动刷新</div>',
    '<div class="hint">手机 App 的「板端地址」填：' + ips.map(function (u) { return '<code>' + esc(u) + '</code>'; }).join(' 或 ') + '<br>',
    '手机需与电脑在同一局域网；Windows 首次运行可能弹防火墙提示，选择「允许访问」。</div>',
    cards || '<div class="card">没有找到演示数据</div>',
    '<footer>数据来源：entry/src/main/resources/rawfile/mock · 演示用，非真实板端输出</footer>',
    '</div></body></html>'
  ].join('');
}

function bar(label, value, color) {
  if (value === null || value === undefined) {
    return '<div class="bar"><i>' + label + '</i><div class="track"></div><em>—</em></div>';
  }
  const w = Math.max(0, Math.min(1, value)) * 100;
  return '<div class="bar"><i>' + label + '</i><div class="track"><div class="fill" style="width:' + w + '%;background:' + color + '"></div></div><em>' + value.toFixed(2) + '</em></div>';
}

function lanIps() {
  const out = [];
  const ifaces = os.networkInterfaces();
  Object.keys(ifaces).forEach(function (name) {
    (ifaces[name] || []).forEach(function (info) {
      if (info.family === 'IPv4' && !info.internal) {
        out.push(info.address);
      }
    });
  });
  return out;
}

function sendJson(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Access-Control-Allow-Origin': '*', 'Content-Length': Buffer.byteLength(body) });
  res.end(body);
}

function serveReportPdf(res, pieceId, fresh) {
  const piece = String(pieceId || '').trim();
  if (!/^[A-Za-z0-9_-]{1,32}$/.test(piece)) {
    sendJson(res, 400, { error: 'bad piece id' });
    return;
  }
  ensureLive(piece);
  setLiveStep('report', 'run', null);
  broadcastLive();
  const cacheDir = path.join(REPORT_DIR, 'cache');
  fs.mkdirSync(cacheDir, { recursive: true });
  const out = path.join(cacheDir, piece + '.pdf');
  const sample = path.join(REPORT_DIR, piece + '.pdf');
  const meta = path.join(REPORT_DIR, piece + '.meta.json');

  let file = '';
  if (!fresh && fs.existsSync(sample)) {
    file = sample;                       // 预生成样例优先，现场演示更快
  } else if (!fresh && fs.existsSync(out)) {
    file = out;
  }
  if (!file) {
    const args = [REPORT_PY, '--piece', piece, '--out', out, '--data-dir', MOCK_DIR];
    if (fs.existsSync(meta)) {
      args.push('--meta', meta);
    }
    console.log('  生成报告 PDF:', piece, '->', out);
    // stdio 用 inherit：沙箱/受限环境里 pipe 会 EPERM，Python 的日志直接打到本服务控制台
    const r = spawnSync(PYTHON, args, { cwd: ROOT, timeout: 120000, stdio: 'inherit' });
    if (r.error || r.status !== 0) {
      setLiveStep('report', 'fail', { error: 'report generation failed', piece_id: piece });
      broadcastLive();
      sendJson(res, 500, { error: 'report generation failed', detail: String((r.error && r.error.message) || ('exit ' + r.status)) });
      return;
    }
    file = out;
  }
  const buf = fs.readFileSync(file);
  setLivePiece(piece);
  setLiveStep('report', 'ok', { bytes: buf.length, piece_id: piece });
  recordHistory();
  broadcastLive();
  res.writeHead(200, {
    'Content-Type': 'application/pdf',
    'Content-Length': buf.length,
    'Content-Disposition': 'inline; filename="' + piece + '.pdf"',
    'Cache-Control': 'no-cache',
    'Access-Control-Allow-Origin': '*'
  });
  res.end(buf);
}

function serveSection(res, urlPath) {
  const parts = urlPath.split('/').filter(Boolean);
  const dir = parts.length >= 2 ? parts[parts.length - 2] : '';
  const name = /^P\d+-P\d+$/.test(dir) ? dir + '.png' : path.basename(urlPath);
  const file = path.join(SECTION_DIR, name);
  if (!file.startsWith(SECTION_DIR) || !fs.existsSync(file)) {
    sendJson(res, 404, { error: 'section not found' });
    return;
  }
  const buf = fs.readFileSync(file);
  res.writeHead(200, { 'Content-Type': 'image/png', 'Content-Length': buf.length, 'Cache-Control': 'no-cache' });
  res.end(buf);
}

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.glb': 'model/gltf-binary',
  '.gltf': 'model/gltf+json',
  '.wav': 'audio/wav',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.svg': 'image/svg+xml'
};

function safeJoin(base, rel) {
  const target = path.resolve(base, rel);
  const root = path.resolve(base);
  if (target !== root && !target.startsWith(root + path.sep)) {
    return null;
  }
  return target;
}

function serveStatic(res, base, rel) {
  let decoded;
  try {
    decoded = decodeURIComponent(rel);
  } catch (e) {
    sendJson(res, 400, { error: 'bad path' });
    return;
  }
  const file = safeJoin(base, decoded);
  if (!file || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
    sendJson(res, 404, { error: 'not found' });
    return;
  }
  const buf = fs.readFileSync(file);
  const type = MIME[path.extname(file).toLowerCase()] || 'application/octet-stream';
  res.writeHead(200, {
    'Content-Type': type,
    'Content-Length': buf.length,
    'Cache-Control': 'no-cache',
    'Access-Control-Allow-Origin': '*'
  });
  res.end(buf);
}

const server = http.createServer(function (req, res) {
  const url = new URL(req.url, 'http://localhost');
  // 容忍客户端把基础地址写成 "...:8080/"，避免拼出 //quality 之类的路径匹配失败
  const p = url.pathname.replace(/\/{2,}/g, '/').replace(/\/+$/, '') || '/';
  console.log(new Date().toLocaleTimeString(), req.method, p);

  if (req.method === 'OPTIONS') {
    res.writeHead(204, { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Methods': 'GET,POST,OPTIONS', 'Access-Control-Allow-Headers': 'Content-Type' });
    res.end();
    return;
  }

  if (req.method === 'GET' && (p === '/' || p === '/index.html')) {
    const html = dashboardHtml();
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Content-Length': Buffer.byteLength(html) });
    res.end(html);
    return;
  }

  if (req.method === 'GET' && p === '/version') {
    sendJson(res, 200, { version: 'mock-1.0.0', name: 'shizhui-mock' });
    return;
  }

  if (req.method === 'GET' && (p === '/3d' || p === '/3d.html' || p === '/viewer')) {
    serveStatic(res, WEB_DIR, 'viewer3d.html');
    return;
  }

  if (req.method === 'GET' && (p === '/live' || p === '/live.html')) {
    serveStatic(res, WEB_DIR, 'live.html');
    return;
  }

  if (req.method === 'GET' && p === '/api/live') {
    sendJson(res, 200, livePayload());
    return;
  }

  if (req.method === 'GET' && p === '/events') {
    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-cache, no-transform',
      'Connection': 'keep-alive',
      'X-Accel-Buffering': 'no',
      'Access-Control-Allow-Origin': '*'
    });
    res.write('retry: 2000\n\n');
    sendSseEvent(res, livePayload());
    sseClients.add(res);
    const heartbeat = setInterval(function () {
      try {
        res.write(': ping\n\n');
      } catch (e) {
        /* ignore */
      }
    }, 15000);
    req.on('close', function () {
      clearInterval(heartbeat);
      sseClients.delete(res);
    });
    return;
  }

  if (req.method === 'GET' && p.startsWith('/vendor/')) {
    serveStatic(res, VENDOR_DIR, p.slice('/vendor/'.length));
    return;
  }

  if (req.method === 'GET' && p.startsWith('/models/')) {
    serveStatic(res, MODELS_DIR, p.slice('/models/'.length));
    return;
  }

  if (req.method === 'GET' && p.startsWith('/audio/')) {
    serveStatic(res, AUDIO_DIR, p.slice('/audio/'.length));
    return;
  }

  if (req.method === 'GET' && p === '/api/state') {
    sendJson(res, 200, state());
    return;
  }

  if (req.method === 'GET' && p.startsWith('/assets/')) {
    serveSection(res, p);
    return;
  }

  if (req.method === 'POST' && p === '/match') {
    let body = '';
    req.on('data', function (chunk) { body += chunk; });
    req.on('end', function () {
      let pieceId = 'P03';
      try {
        const input = JSON.parse(body || '{}');
        if (input.piece_id) {
          pieceId = String(input.piece_id);
        }
      } catch (e) {
      }
      const data = loadCandidates(pieceId);
      if (!data) {
        sendJson(res, 404, { error: 'no mock data for ' + pieceId });
        return;
      }
      const out = JSON.parse(JSON.stringify(data));
      out.elapsed_ms = Math.floor(21000 + Math.random() * 5000);
      out.generated_at = new Date().toISOString();
      ensureLive(pieceId);
      live.candidates = out.candidates;
      live.elapsed_ms = out.elapsed_ms;
      setLiveStep('match', 'ok', {
        elapsed_ms: out.elapsed_ms,
        generated_at: out.generated_at,
        candidates: out.candidates
      });
      recordHistory();
      broadcastLive();
      sendJson(res, 200, out);
    });
    return;
  }

  // 其余板端接口先给桩，方便 App 后续联调
  if (req.method === 'POST' && p === '/quality') {
    // 必须先把请求体读完再响应，否则几十 MB 的视频上传会被提前断流
    let requestBytes = 0;
    req.on('data', function (chunk) { requestBytes += chunk.length; });
    req.on('end', function () {
      const result = { pass: true, reason: '', suggestion: '', n_frames: 38 };
      beginLive();
      setLiveStep('quality', 'ok', {
        pass: result.pass,
        reason: result.reason,
        suggestion: result.suggestion,
        n_frames: result.n_frames,
        request_bytes: requestBytes
      });
      broadcastLive();
      sendJson(res, 200, result);
    });
    return;
  }
  if (req.method === 'POST' && p === '/piece/upload') {
    const chunks = [];
    req.on('data', function (chunk) { chunks.push(chunk); });
    req.on('end', function () {
      const buf = Buffer.concat(chunks);
      const meta = parseUploadMeta(buf, req.headers['content-type']);
      let pieceId = meta && meta.piece_id ? String(meta.piece_id) : '';
      if (!pieceId) {
        const m = /"piece_id"\s*:\s*"([^"]+)"/.exec(buf.toString('latin1'));
        pieceId = m ? m[1] : 'P03';
      }
      ensureLive(pieceId);
      live.meta = meta;
      setLiveStep('upload', 'ok', {
        ok: true,
        piece_id: pieceId,
        upload_bytes: buf.length,
        meta: meta
      });
      broadcastLive();
      sendJson(res, 200, { piece_id: pieceId, ok: true });
    });
    return;
  }
  if (req.method === 'POST' && p === '/fracture') {
    let body = '';
    req.on('data', function (chunk) { body += chunk; });
    req.on('end', function () {
      let pieceId = 'P03';
      try {
        const input = JSON.parse(body || '{}');
        if (input.piece_id) {
          pieceId = String(input.piece_id);
        }
      } catch (e) {
      }
      const result = {
        piece_id: pieceId,
        fracture_area_mm2: 1280.5,
        iou_est: 0.78,
        boundary_points: 256,
        path: '30_fracture/' + pieceId + '_fracture.ply'
      };
      ensureLive(pieceId);
      setLiveStep('fracture', 'ok', result);
      broadcastLive();
      sendJson(res, 200, result);
    });
    return;
  }
  if (req.method === 'GET' && p === '/report/pdf') {
    const piece = url.searchParams.get('piece_id') || url.searchParams.get('piece') || 'P03';
    serveReportPdf(res, piece, url.searchParams.get('fresh') === '1');
    return;
  }
  if (req.method === 'GET' && p === '/report') {
    const pieceId = url.searchParams.get('piece_id') || 'P03';    const data = loadCandidates(pieceId);
    const top = data && data.candidates && data.candidates[0] ? data.candidates[0] : null;
    ensureLive(pieceId);
    setLiveStep('report', 'ok', {
      piece_id: pieceId,
      summary: top
        ? `${pieceId} 最可能与 ${top.piece_id} 缀合，置信度 ${(top.score * 100).toFixed(1)}%`
        : '暂无候选',
      candidate_count: data ? data.candidates.length : 0
    });
    broadcastLive();
    sendJson(res, 200, {
      piece_id: pieceId,
      generated_at: new Date().toISOString(),
      summary: top
        ? `${pieceId} 最可能与 ${top.piece_id} 缀合，置信度 ${(top.score * 100).toFixed(1)}%`
        : '暂无候选',
      top: top,
      candidate_count: data ? data.candidates.length : 0,
      evidence: top ? {
        shape: top.shape,
        pattern: top.pattern,
        text: top.text,
        rmse_mm: top.rmse_mm,
        contact_ratio: top.contact_ratio
      } : null
    });
    return;
  }

  sendJson(res, 404, { error: 'not found' });
});

server.listen(PORT, '0.0.0.0', function () {
  console.log('');
  console.log('拾缀 · 演示数据服务已启动');
  console.log('  电脑浏览: http://localhost:' + PORT);
  console.log('  实时监测: http://localhost:' + PORT + '/live');
  console.log('  3D 预览: http://localhost:' + PORT + '/3d');
  lanIps().forEach(function (ip) {
    console.log('  手机 App: http://' + ip + ':' + PORT);
  });
  console.log('  Ctrl+C 停止');
  console.log('');
});
