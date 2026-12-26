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
const { spawnSync, spawn } = require('child_process');

const ROOT = path.join(__dirname, '..');
const MOCK_DIR = path.join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile', 'mock');
const SECTION_DIR = path.join(MOCK_DIR, 'sections');
const REPORT_DIR = path.join(__dirname, 'mock-reports');
const REPORT_PY = path.join(__dirname, 'report', 'report_pdf.py');
const WEB_DIR = path.join(__dirname, 'web');
const VENDOR_DIR = path.join(WEB_DIR, 'vendor');
const MODELS_DIR = path.join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile', 'models');
const AUDIO_DIR = path.join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile', 'audio');
const LIB_DIR = path.join(__dirname, 'mock-libraries');
const LIB_FILE = path.join(LIB_DIR, 'libraries.json');
const PAIR_DIR = path.join(MODELS_DIR, 'pairs');
const DYN_DIR = path.join(REPORT_DIR, 'cache', 'dyn');
function detectPython() {
  if (process.env.PYTHON) return process.env.PYTHON;
  const dirs = [process.env.LOCALAPPDATA || '', process.env.APPDATA || ''];
  for (let i = 0; i < dirs.length; i++) {
    if (!dirs[i]) continue;
    const p = path.join(dirs[i], 'dsh-desktop', 'harness', 'dsh-runtimes', 'dsh-primary-runtime', 'dependencies', 'python', 'python.exe');
    try {
      if (fs.existsSync(p)) return p;
    } catch (e) {
    }
  }
  const local = path.join(ROOT, '.venv', 'Scripts', 'python.exe');
  try {
    if (fs.existsSync(local)) return local;
  } catch (e) {
  }
  return process.platform === 'win32' ? 'python' : 'python3';
}
const PYTHON = detectPython();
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

/** 最近一次 /match 的结果（双片互拼或库内比对可能是动态生成的） */
function loadLatestCandidates(pieceId) {
  try {
    const dyn = path.join(DYN_DIR, `candidates_${pieceId}.json`);
    if (fs.existsSync(dyn)) {
      return readJson(dyn);
    }
  } catch (e) {
  }
  return loadCandidates(pieceId);
}

/* ======================= 用户碎片数据库（方案 B） ======================= */
// 每个数据库有 id、名称、若干预导入碎片模型；持久化在 tools/mock-libraries/。
// 真实板端把同样的结构放到 SQLite / 文件目录即可，App 只依赖下面这些 HTTP 接口。

function seedLibraryPieces() {
  return loadPieces().map(function (p) {
    return {
      piece_id: p.id,
      name: p.name,
      origin: 'builtin',
      size: 0,
      imported_at: nowIso()
    };
  });
}

function writeLibraries(data) {
  fs.mkdirSync(LIB_DIR, { recursive: true });
  fs.writeFileSync(LIB_FILE, JSON.stringify(data, null, 2), 'utf8');
}

function readLibraries() {
  try {
    const data = readJson(LIB_FILE);
    if (data && Array.isArray(data.libraries)) {
      return data;
    }
  } catch (e) {
  }
  const seed = {
    libraries: [
      {
        id: 'lib_demo',
        name: '演示库',
        created_at: nowIso(),
        updated_at: nowIso(),
        pieces: seedLibraryPieces()
      }
    ]
  };
  try {
    writeLibraries(seed);
  } catch (e) {
  }
  return seed;
}

function libraryPublic(lib) {
  return {
    id: lib.id,
    name: lib.name,
    created_at: lib.created_at,
    updated_at: lib.updated_at,
    piece_count: (lib.pieces || []).length,
    pieces: lib.pieces || []
  };
}

function findLibrary(id) {
  const data = readLibraries();
  return data.libraries.find(function (l) { return l.id === id; }) || null;
}

function pieceDisplayName(pieceId) {
  const builtin = loadPieces().find(function (p) { return p.id === pieceId; });
  if (builtin) {
    return builtin.name;
  }
  const libs = readLibraries().libraries;
  for (let i = 0; i < libs.length; i++) {
    const hit = (libs[i].pieces || []).find(function (p) { return p.piece_id === pieceId; });
    if (hit) {
      return hit.name || pieceId;
    }
  }
  return pieceId;
}

/** 简单 multipart 解析：返回 { fields, files: [{name, filename, data}] } */
function parseMultipart(buf, contentType) {
  try {
    const m = /boundary=([^;]+)/i.exec(contentType || '');
    if (!m) {
      return null;
    }
    const boundary = m[1].trim().replace(/^"|"$/g, '');
    const raw = buf.toString('latin1');
    const parts = raw.split('--' + boundary);
    const fields = {};
    const files = [];
    for (let i = 1; i < parts.length; i++) {
      let part = parts[i];
      if (part.startsWith('--')) {
        break;
      }
      if (part.startsWith('\r\n')) {
        part = part.slice(2);
      }
      if (part.endsWith('\r\n')) {
        part = part.slice(0, -2);
      }
      const headEnd = part.indexOf('\r\n\r\n');
      if (headEnd < 0) {
        continue;
      }
      const headers = part.slice(0, headEnd);
      const body = part.slice(headEnd + 4);
      const nameMatch = /name="([^"]+)"/.exec(headers);
      const fileMatch = /filename="([^"]*)"/.exec(headers);
      if (!nameMatch) {
        continue;
      }
      const bodyBuf = Buffer.from(body, 'latin1');
      if (fileMatch) {
        files.push({ name: nameMatch[1], filename: fileMatch[1], data: bodyBuf });
      } else {
        fields[nameMatch[1]] = bodyBuf.toString('utf8');
      }
    }
    return { fields: fields, files: files };
  } catch (e) {
    return null;
  }
}

function readBody(req, limit) {
  return new Promise(function (resolve, reject) {
    const chunks = [];
    let total = 0;
    req.on('data', function (chunk) {
      total += chunk.length;
      if (limit && total > limit) {
        reject(new Error('body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', function () { resolve(Buffer.concat(chunks)); });
    req.on('error', reject);
  });
}

function readJsonBody(req) {
  return readBody(req, 1024 * 1024).then(function (buf) {
    try {
      return JSON.parse(buf.toString('utf8') || '{}');
    } catch (e) {
      return {};
    }
  });
}

/* ======================= 电脑端桥接：App / 大屏 <-> 真实板端 ======================= */
// 设置环境变量 BOARD_URL（例如 http://127.0.0.1:8080）后启用桥接模式：
//   App 仍然只连电脑端（本服务）；
//   电脑端把质检/上传/断口/匹配/报告转发给 RK3588 板端；
//   上传模型阶段在电脑上跑 COLMAP 重建（board/code/recon），再把 GLB 交给板端分析；
//   电脑大屏通过 /live 实时接收同一个活任务。
const BOARD_URL = String(process.env.BOARD_URL || process.env.SHIZHUI_BOARD_URL || '').trim().replace(/\/+$/, '');
const BRIDGE = BOARD_URL.length > 0;
const PC_DATA_DIR = process.env.SHIZHUI_PC_DATA
  ? path.resolve(process.env.SHIZHUI_PC_DATA)
  : path.join(__dirname, 'pc-data');
const RECON_MODE = String(process.env.SHIZHUI_RECON || 'auto').toLowerCase(); // auto | off | require
const RECON_DIR = path.join(ROOT, 'board', 'code', 'recon');

function boardRequest(method, relPath, body, contentType, timeoutMs) {
  return new Promise(function (resolve, reject) {
    try {
      const u = new URL(relPath, BOARD_URL + '/');
      const headers = {};
      let payload = body;
      if (payload !== undefined && payload !== null) {
        if (!Buffer.isBuffer(payload)) {
          payload = Buffer.from(String(payload), 'utf8');
        }
        headers['Content-Length'] = String(payload.length);
      }
      if (contentType) {
        headers['Content-Type'] = contentType;
      }
      const req = http.request({
        hostname: u.hostname,
        port: u.port || 80,
        path: u.pathname + u.search,
        method: method,
        headers: headers
      }, function (resp) {
        const chunks = [];
        resp.on('data', function (c) { chunks.push(c); });
        resp.on('end', function () {
          resolve({ status: resp.statusCode || 502, headers: resp.headers, body: Buffer.concat(chunks) });
        });
      });
      req.on('error', reject);
      if (timeoutMs) {
        req.setTimeout(timeoutMs, function () {
          req.destroy(new Error('board request timeout'));
        });
      }
      if (payload) {
        req.write(payload);
      }
      req.end();
    } catch (e) {
      reject(e);
    }
  });
}

function bridgeMultipart(fields, files) {
  const boundary = '----ShizhuiBridge' + Date.now() + Math.random().toString(36).slice(2, 6);
  const chunks = [];
  Object.keys(fields || {}).forEach(function (k) {
    chunks.push(Buffer.from('--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="' + k + '"\r\n\r\n' + String(fields[k]) + '\r\n', 'utf8'));
  });
  (files || []).forEach(function (f) {
    chunks.push(Buffer.from('--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="' + f.name + '"; filename="' + f.filename + '"\r\n' +
      'Content-Type: ' + (f.contentType || 'application/octet-stream') + '\r\n\r\n', 'utf8'));
    chunks.push(f.data);
    chunks.push(Buffer.from('\r\n'));
  });
  chunks.push(Buffer.from('--' + boundary + '--\r\n'));
  return { buf: Buffer.concat(chunks), contentType: 'multipart/form-data; boundary=' + boundary };
}

function bridgeUploadModel(pieceId, meta, glbBuf, denseBuf) {
  const files = [
    { name: 'model', filename: pieceId + '.glb', contentType: 'model/gltf-binary', data: glbBuf },
    { name: 'meta.json', filename: 'meta.json', contentType: 'application/json',
      data: Buffer.from(JSON.stringify(meta || { piece_id: pieceId }), 'utf8') }
  ];
  if (denseBuf) {
    files.push({ name: 'dense.ply', filename: pieceId + '_dense.ply', contentType: 'application/octet-stream', data: denseBuf });
  }
  const mp = bridgeMultipart({ piece_id: pieceId }, files);
  return boardRequest('POST', '/piece/upload', mp.buf, mp.contentType, 180000);
}

function runPcRecon(pieceId) {
  if (RECON_MODE === 'off') {
    return { ok: false, source: 'uploaded', reason: 'SHIZHUI_RECON=off，跳过电脑重建' };
  }
  const raw = path.join(PC_DATA_DIR, '00_raw', pieceId, 'raw.mp4');
  if (!fs.existsSync(raw)) {
    return { ok: false, source: 'uploaded', reason: '缺少原始视频，跳过电脑重建' };
  }
  const reconPy = path.join(RECON_DIR, 'recon.py');
  const meshPy = path.join(RECON_DIR, 'mesh_piece.py');
  if (!fs.existsSync(reconPy) || !fs.existsSync(meshPy)) {
    return { ok: false, source: 'uploaded', reason: '缺少 board/code/recon 重建脚本' };
  }
  const env = Object.assign({}, process.env, { SHIZHUI_DATA_DIR: PC_DATA_DIR });
  const recDir = path.join(PC_DATA_DIR, '10_recon', pieceId);
  const meshFile = path.join(PC_DATA_DIR, '20_mesh', pieceId + '.glb');
  const startedAt = Date.now();
  const r1 = spawnSync(PYTHON, [reconPy, pieceId, 'all'], {
    cwd: ROOT, env: env, timeout: 900000, maxBuffer: 32 * 1024 * 1024
  });
  const tail = function (b) { return (b || Buffer.from('')).toString('utf8').slice(-800); };
  if (r1.error || r1.status !== 0) {
    return { ok: false, source: 'uploaded', reason: '电脑重建失败: ' + (r1.error ? r1.error.message : tail(r1.stderr)) };
  }
  let scale = 0;
  try {
    const sf = path.join(recDir, 'scale.json');
    if (!fs.existsSync(sf)) {
      return { ok: false, source: 'uploaded', reason: '未找到 ArUco 尺度文件（scale.json），无法换算毫米尺度' };
    }
    const sj = JSON.parse(fs.readFileSync(sf, 'utf8'));
    if (sj.ok === false) {
      return { ok: false, source: 'uploaded', reason: 'ArUco 尺度标定失败：' + (sj.reason || '未识别到 40mm 基准卡') };
    }
    scale = Number(sj.scale_mm_per_unit || sj.mm_per_unit || sj.scale || 0);
    if (!(scale > 0)) {
      return { ok: false, source: 'uploaded', reason: 'ArUco 尺度无效（scale_mm_per_unit 缺失）' };
    }
  } catch (e) {
    return { ok: false, source: 'uploaded', reason: '读取 ArUco 尺度失败：' + (e && e.message ? e.message : String(e)) };
  }
  const r2 = spawnSync(PYTHON, [meshPy, pieceId, '--scale', String(scale)], {
    cwd: ROOT, env: env, timeout: 600000, maxBuffer: 32 * 1024 * 1024
  });
  if (r2.error || r2.status !== 0) {
    return { ok: false, source: 'uploaded', reason: '电脑网格化失败: ' + (r2.error ? r2.error.message : tail(r2.stderr)) };
  }
  if (!fs.existsSync(meshFile)) {
    return { ok: false, source: 'uploaded', reason: '电脑重建完成但未生成 GLB' };
  }
  const dense = path.join(recDir, pieceId + '_dense.ply');
  return {
    ok: true, source: 'recon', glbPath: meshFile,
    densePath: fs.existsSync(dense) ? dense : '',
    recon_ms: Date.now() - startedAt, scale: scale
  };
}

function syncLibraryPieceToBoard(pieceId, glbBuf, name) {
  if (!BRIDGE) {
    return Promise.resolve({ ok: true, skipped: true });
  }
  const meta = { piece_id: pieceId, name: name || pieceId, origin: 'library', source: 'pc-library' };
  return bridgeUploadModel(pieceId, meta, glbBuf, null).then(function (up) {
    if (up.status !== 200) {
      throw new Error('板端模型上传失败 HTTP ' + up.status + ' ' + up.body.toString('utf8').slice(0, 200));
    }
    return boardRequest('POST', '/fracture', JSON.stringify({ piece_id: pieceId, auto: true }),
      'application/json', 600000).then(function (fr) {
      if (fr.status !== 200) {
        throw new Error('板端断口分割失败 HTTP ' + fr.status + ' ' + fr.body.toString('utf8').slice(0, 200));
      }
      return { ok: true, upload: up.body.toString('utf8'), fracture: fr.body.toString('utf8') };
    });
  });
}

/* ======================= 电脑桥接：进程执行与请求转发 ======================= */

function runProcess(cmd, args, opts, timeoutMs) {
  return new Promise(function (resolve) {
    let stdout = '';
    let stderr = '';
    let done = false;
    let child;
    try {
      child = spawn(cmd, args, opts);
    } catch (e) {
      resolve({ error: e });
      return;
    }
    const finish = function (result) {
      if (!done) {
        done = true;
        clearTimeout(timer);
        resolve(result);
      }
    };
    const timer = setTimeout(function () {
      try {
        child.kill();
      } catch (e) {
      }
      finish({ status: -1, stdout: stdout, stderr: stderr || 'timeout' });
    }, timeoutMs || 600000);
    if (child.stdout) {
      child.stdout.on('data', function (b) {
        stdout = (stdout + b.toString('utf8')).slice(-200000);
      });
    }
    if (child.stderr) {
      child.stderr.on('data', function (b) {
        stderr = (stderr + b.toString('utf8')).slice(-20000);
      });
    }
    child.on('error', function (e) {
      finish({ error: e });
    });
    child.on('close', function (code) {
      finish({ status: code, stdout: stdout, stderr: stderr });
    });
  });
}

/** 异步电脑端重建（COLMAP + 网格化），不阻塞 mock-server 的 SSE / 轮询 */
async function runPcReconAsync(pieceId) {
  if (RECON_MODE === 'off') {
    return { ok: false, source: 'uploaded', reason: 'SHIZHUI_RECON=off，跳过电脑重建' };
  }
  const raw = path.join(PC_DATA_DIR, '00_raw', pieceId, 'raw.mp4');
  if (!fs.existsSync(raw)) {
    return { ok: false, source: 'uploaded', reason: '缺少原始视频，跳过电脑重建' };
  }
  const reconPy = path.join(RECON_DIR, 'recon.py');
  const meshPy = path.join(RECON_DIR, 'mesh_piece.py');
  if (!fs.existsSync(reconPy) || !fs.existsSync(meshPy)) {
    return { ok: false, source: 'uploaded', reason: '缺少 board/code/recon 重建脚本' };
  }
  const env = Object.assign({}, process.env, { SHIZHUI_DATA_DIR: PC_DATA_DIR });
  const recDir = path.join(PC_DATA_DIR, '10_recon', pieceId);
  const meshFile = path.join(PC_DATA_DIR, '20_mesh', pieceId + '.glb');
  const startedAt = Date.now();
  const tail = function (b) {
    return String(b || '').slice(-800);
  };
  const r1 = await runProcess(PYTHON, [reconPy, pieceId, 'all'], { cwd: ROOT, env: env }, 900000);
  if (r1.error || r1.status !== 0) {
    return {
      ok: false, source: 'uploaded',
      reason: '电脑重建失败: ' + (r1.error ? r1.error.message : tail(r1.stderr))
    };
  }
  let scale = 0;
  try {
    const sf = path.join(recDir, 'scale.json');
    if (!fs.existsSync(sf)) {
      return { ok: false, source: 'uploaded', reason: '未找到 ArUco 尺度文件（scale.json），无法换算毫米尺度' };
    }
    const sj = JSON.parse(fs.readFileSync(sf, 'utf8'));
    if (sj.ok === false) {
      return { ok: false, source: 'uploaded', reason: 'ArUco 尺度标定失败：' + (sj.reason || '未识别到 40mm 基准卡') };
    }
    scale = Number(sj.scale_mm_per_unit || sj.mm_per_unit || sj.scale || 0);
    if (!(scale > 0)) {
      return { ok: false, source: 'uploaded', reason: 'ArUco 尺度无效（scale_mm_per_unit 缺失）' };
    }
  } catch (e) {
    return { ok: false, source: 'uploaded', reason: '读取 ArUco 尺度失败：' + (e && e.message ? e.message : String(e)) };
  }
  const r2 = await runProcess(PYTHON, [meshPy, pieceId, '--scale', String(scale)],
    { cwd: ROOT, env: env }, 600000);
  if (r2.error || r2.status !== 0) {
    return {
      ok: false, source: 'uploaded',
      reason: '电脑网格化失败: ' + (r2.error ? r2.error.message : tail(r2.stderr))
    };
  }
  if (!fs.existsSync(meshFile)) {
    return { ok: false, source: 'uploaded', reason: '电脑重建完成但未生成 GLB' };
  }
  const dense = path.join(recDir, pieceId + '_dense.ply');
  return {
    ok: true, source: 'recon', glbPath: meshFile,
    densePath: fs.existsSync(dense) ? dense : '',
    recon_ms: Date.now() - startedAt, scale: scale
  };
}

function bridgeJson(resp) {
  try {
    return JSON.parse(resp.body.toString('utf8') || '{}');
  } catch (e) {
    return { error: resp.body.toString('utf8').slice(0, 300) };
  }
}

function bridgeMatch(req, res, input) {
  const pieceId = String(input.piece_id || 'P03');
  const topk = Number(input.topk || 3) || 3;
  const mode = input.mode === 'pair' || input.mode === 'library' ? input.mode : 'single';
  const candidateId = String(input.candidate_id || input.candidate || '').trim();
  const libraryId = String(input.library_id || input.libraryId || '').trim();
  let libraryName = '';
  let pieces = [];
  if (mode === 'pair') {
    if (!candidateId) {
      sendJson(res, 400, { error: '双片互拼模式需要 candidate_id' });
      return;
    }
    if (candidateId === pieceId) {
      sendJson(res, 400, { error: 'candidate_id 不能与 piece_id 相同' });
      return;
    }
  } else if (mode === 'library') {
    const lib = findLibrary(libraryId);
    if (!lib) {
      sendJson(res, 404, { error: '数据库不存在' });
      return;
    }
    pieces = (lib.pieces || []).filter(function (p) { return p.origin !== 'builtin'; })
      .map(function (p) { return p.piece_id; });
    libraryName = lib.name || '';
    if (!pieces.length) {
      sendJson(res, 400, { error: '该数据库还没有已导入的模型（演示内置碎片未同步到板端）' });
      return;
    }
  }
  const payload = {
    piece_id: pieceId, topk: topk, mode: mode,
    library_id: libraryId, library_name: libraryName, library_pieces: pieces
  };
  if (candidateId) {
    payload.candidate_id = candidateId;
  }
  touchLive(req, pieceId);
  live.mode = mode;
  live.library_id = libraryId;
  live.library_name = libraryName;
  live.pair = mode === 'pair' ? [pieceId, candidateId] : [];
  setLiveStep('match', 'run', { mode: mode, library_id: libraryId, library_name: libraryName });
  broadcastLive();
  boardRequest('POST', '/match', JSON.stringify(payload), 'application/json', 600000).then(function (resp) {
    const out = bridgeJson(resp);
    if (resp.status !== 200 || out.error) {
      setLiveStep('match', 'fail', { error: out.error || ('板端匹配失败 HTTP ' + resp.status) });
      broadcastLive();
      sendJson(res, resp.status === 200 ? 502 : resp.status, {
        error: out.error || ('板端匹配失败 HTTP ' + resp.status),
        detail: out.stderr || out.trace || ''
      });
      return;
    }
    out.piece_id = out.piece_id || pieceId;
    out.mode = mode;
    out.library_id = libraryId;
    out.library_name = libraryName;
    out.candidate_id = candidateId || null;
    out.candidates = (out.candidates || []).map(function (c) {
      if (c.pair_glb && !/^https?:\/\//i.test(c.pair_glb)) {
        c.pair_glb = 'assets/' + String(c.pair_glb).replace(/^\/+/, '');
      }
      return c;
    });
    if (!out.elapsed_ms) {
      out.elapsed_ms = out.stage_ms && out.stage_ms.match ? out.stage_ms.match : 0;
    }
    if (!out.generated_at) {
      out.generated_at = nowIso();
    }
    rememberCandidates(out);
    live.mode = out.mode;
    live.library_id = out.library_id;
    live.library_name = out.library_name;
    live.pair = mode === 'pair' && candidateId ? [pieceId, candidateId] : [];
    live.candidates = out.candidates;
    live.elapsed_ms = out.elapsed_ms;
    setLiveStep('match', 'ok', {
      elapsed_ms: out.elapsed_ms,
      generated_at: out.generated_at,
      mode: out.mode,
      library_id: out.library_id,
      library_name: out.library_name,
      candidates: out.candidates
    });
    recordHistory();
    broadcastLive();
    sendJson(res, 200, out);
  }).catch(function (err) {
    setLiveStep('match', 'fail', { error: '无法连接板端：' + (err && err.message ? err.message : String(err)) });
    broadcastLive();
    sendJson(res, 502, { error: '无法连接板端：' + (err && err.message ? err.message : String(err)) });
  });
}

function bridgeQuality(req, res, buf) {
  const mp = parseMultipart(buf, req.headers['content-type']) || { fields: {}, files: [] };
  let pieceId = String(mp.fields['piece_id'] || mp.fields['id'] || '').trim() || 'P99';
  const rawDir = path.join(PC_DATA_DIR, '00_raw', pieceId);
  fs.mkdirSync(rawDir, { recursive: true });
  (mp.files || []).forEach(function (f) {
    const fname = String(f.filename || f.name || '').toLowerCase();
    if (/\.mp4$/i.test(fname) || f.name === 'raw.mp4') {
      fs.writeFileSync(path.join(rawDir, 'raw.mp4'), f.data);
    } else if (/card/i.test(f.name || '') || /\.(jpg|jpeg|png)$/i.test(fname)) {
      fs.writeFileSync(path.join(rawDir, 'card.jpg'), f.data);
    }
  });
  touchLive(req, pieceId);
  live.meta = Object.assign({}, live.meta || {}, { piece_id: pieceId, raw_bytes: buf.length });
  boardRequest('POST', '/quality', buf, req.headers['content-type'], 180000).then(function (resp) {
    const out = bridgeJson(resp);
    if (resp.status !== 200) {
      setLiveStep('quality', 'fail', { error: out.error || ('板端质检失败 HTTP ' + resp.status) });
      broadcastLive();
      sendJson(res, resp.status, {
        error: out.error || ('板端质检失败 HTTP ' + resp.status),
        detail: out.stderr || out.trace || ''
      });
      return;
    }
    out.piece_id = out.piece_id || pieceId;
    setLiveStep('quality', 'ok', {
      pass: !!out.pass,
      reason: out.reason || '',
      suggestion: out.suggestion || '',
      n_frames: out.n_frames || 0,
      metrics: out.metrics || {},
      request_bytes: buf.length
    });
    broadcastLive();
    sendJson(res, 200, out);
  }).catch(function (err) {
    const msg = '无法连接板端：' + (err && err.message ? err.message : String(err));
    setLiveStep('quality', 'fail', { error: msg });
    broadcastLive();
    sendJson(res, 502, { error: msg });
  });
}

function bridgeUpload(req, res, buf) {
  const mp = parseMultipart(buf, req.headers['content-type']) || { fields: {}, files: [] };
  let meta = {};
  const metaFile = (mp.files || []).find(function (f) {
    return f.name === 'meta.json' || /meta\.json$/i.test(f.filename || '');
  });
  if (metaFile) {
    try {
      meta = JSON.parse(metaFile.data.toString('utf8'));
    } catch (e) {
      meta = {};
    }
  }
  const modelFile = (mp.files || []).find(function (f) {
    return f.name === 'model' || /\.glb$/i.test(f.filename || '');
  });
  let pieceId = String(mp.fields['piece_id'] || meta.piece_id || '').trim();
  if (!pieceId && modelFile) {
    pieceId = String(modelFile.filename || '').replace(/\.glb$/i, '');
  }
  if (!pieceId) {
    pieceId = 'P03';
  }
  if (!meta || !Object.keys(meta).length) {
    meta = { piece_id: pieceId };
  }
  const rawDir = path.join(PC_DATA_DIR, '00_raw', pieceId);
  fs.mkdirSync(rawDir, { recursive: true });
  fs.writeFileSync(path.join(rawDir, 'meta.json'), Buffer.from(JSON.stringify(meta, null, 2), 'utf8'));
  (mp.files || []).forEach(function (f) {
    const fname = String(f.filename || '').toLowerCase();
    if (/\.mp4$/i.test(fname)) {
      fs.writeFileSync(path.join(rawDir, 'raw.mp4'), f.data);
    } else if (/\.(jpg|jpeg|png)$/i.test(fname)) {
      fs.writeFileSync(path.join(rawDir, 'card.jpg'), f.data);
    }
  });
  touchLive(req, pieceId);
  live.meta = meta;
  setLiveStep('upload', 'run', {
    piece_id: pieceId,
    upload_bytes: buf.length,
    note: '电脑端重建中…'
  });
  broadcastLive();

  runPcReconAsync(pieceId).then(function (recon) {
    let glbBuf = null;
    let denseBuf = null;
    let source = 'uploaded';
    if (recon.ok) {
      glbBuf = fs.readFileSync(recon.glbPath);
      if (recon.densePath) {
        denseBuf = fs.readFileSync(recon.densePath);
      }
      source = 'recon';
      meta.model_source = 'pc_colmap';
      meta.recon_ms = recon.recon_ms || 0;
    } else {
      // 真实链路：桥接模式下电脑重建是唯一模型来源，绝不回退到手机上传的占位模型
      throw new Error('电脑端重建失败：' + (recon.reason || 'unknown'));
    }
    return bridgeUploadModel(pieceId, meta, glbBuf, denseBuf).then(function (br) {
      const out = bridgeJson(br);
      if (br.status !== 200) {
        throw new Error(out.error || ('板端上传失败 HTTP ' + br.status));
      }
      out.piece_id = out.piece_id || pieceId;
      out.ok = true;
      out.model_source = source;
      out.recon_ms = recon.recon_ms || 0;
      out.recon_note = recon.reason || '';
      live.meta = meta;
      setLiveStep('upload', 'ok', {
        ok: true,
        piece_id: pieceId,
        upload_bytes: buf.length,
        meta: meta,
        model_source: source,
        recon_ms: out.recon_ms
      });
      broadcastLive();
      sendJson(res, 200, out);
    });
  }).catch(function (err) {
    const msg = err && err.message ? err.message : String(err);
    setLiveStep('upload', 'fail', { error: msg });
    broadcastLive();
    sendJson(res, 502, { error: msg });
  });
}

function bridgeFracture(req, res, body) {
  let pieceId = 'P03';
  try {
    const input = JSON.parse(body || '{}');
    if (input.piece_id) {
      pieceId = String(input.piece_id);
    }
  } catch (e) {
  }
  touchLive(req, pieceId);
  setLiveStep('fracture', 'run', { piece_id: pieceId });
  broadcastLive();
  boardRequest('POST', '/fracture', body || '{}', 'application/json', 300000).then(function (resp) {
    const out = bridgeJson(resp);
    if (resp.status !== 200) {
      const msg = out.error || ('板端断口分析失败 HTTP ' + resp.status);
      setLiveStep('fracture', 'fail', { error: msg });
      broadcastLive();
      sendJson(res, resp.status, { error: msg, detail: out.stderr || out.trace || '' });
      return;
    }
    touchLive(req, pieceId);
    setLiveStep('fracture', 'ok', out);
    broadcastLive();
    sendJson(res, 200, out);
  }).catch(function (err) {
    const msg = '无法连接板端：' + (err && err.message ? err.message : String(err));
    setLiveStep('fracture', 'fail', { error: msg });
    broadcastLive();
    sendJson(res, 502, { error: msg });
  });
}

function bridgeReportPdf(req, res, piece, fresh) {
  touchLive(req, piece);
  setLiveStep('report', 'run', { piece_id: piece });
  broadcastLive();
  const q = '/report/pdf?piece_id=' + encodeURIComponent(piece) + (fresh ? '&fresh=1' : '');
  boardRequest('GET', q, null, null, 300000).then(function (resp) {
    if (resp.status !== 200) {
      const msg = '板端报告生成失败 HTTP ' + resp.status;
      setLiveStep('report', 'fail', { error: msg, piece_id: piece });
      broadcastLive();
      sendJson(res, resp.status, { error: msg, detail: resp.body.toString('utf8').slice(0, 300) });
      return;
    }
    setLiveStep('report', 'ok', { piece_id: piece, bytes: resp.body.length, pdf: true });
    recordHistory();
    broadcastLive();
    res.writeHead(200, {
      'Content-Type': resp.headers['content-type'] || 'application/pdf',
      'Content-Length': resp.body.length,
      'Content-Disposition': 'inline; filename="' + piece + '.pdf"',
      'Cache-Control': 'no-cache',
      'Access-Control-Allow-Origin': '*'
    });
    res.end(resp.body);
  }).catch(function (err) {
    const msg = '无法连接板端：' + (err && err.message ? err.message : String(err));
    setLiveStep('report', 'fail', { error: msg, piece_id: piece });
    broadcastLive();
    sendJson(res, 502, { error: msg });
  });
}

function bridgeReportText(req, res, pieceId) {
  touchLive(req, pieceId);
  boardRequest('GET', '/report?piece_id=' + encodeURIComponent(pieceId), null, null, 120000).then(function (resp) {
    const out = bridgeJson(resp);
    if (resp.status !== 200) {
      sendJson(res, resp.status, { error: out.error || ('板端报告失败 HTTP ' + resp.status) });
      return;
    }
    const top = out.top || null;
    setLiveStep('report', 'ok', {
      piece_id: pieceId,
      summary: out.summary || '',
      candidate_count: out.candidate_count || 0
    });
    broadcastLive();
    sendJson(res, 200, out);
  }).catch(function (err) {
    sendJson(res, 502, { error: '无法连接板端：' + (err && err.message ? err.message : String(err)) });
  });
}

/* ======================= 匹配结果构造（单库查询 / 双片互拼 / 库内比对） ======================= */

function hashNum(s) {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

function staticCandidateFor(pieceId, targetId) {
  const data = loadCandidates(pieceId);
  if (!data || !Array.isArray(data.candidates)) {
    return null;
  }
  const hit = data.candidates.find(function (c) { return c.piece_id === targetId; });
  return hit ? JSON.parse(JSON.stringify(hit)) : null;
}

function pairGlbFor(a, b) {
  const names = [a + '-' + b, b + '-' + a];
  for (let i = 0; i < names.length; i++) {
    if (fs.existsSync(path.join(PAIR_DIR, names[i] + '.glb'))) {
      return 'models/pairs/' + names[i] + '.glb';
    }
  }
  return '';
}

function sectionImgFor(a, b) {
  const names = [a + '-' + b, b + '-' + a];
  for (let i = 0; i < names.length; i++) {
    if (fs.existsSync(path.join(SECTION_DIR, names[i] + '.png'))) {
      return '40_match/' + names[i] + '/section.png';
    }
  }
  return '';
}

/** 没有预置匹配数据时，按片号对构造一组确定性的演示候选（仅演示用，非真实算法） */
function synthCandidate(pieceId, targetId, rank) {
  const h = hashNum(pieceId + ':' + targetId);
  const shape = Number((0.58 + (h % 27) / 100).toFixed(2));
  const pattern = Number((0.25 + ((h >> 4) % 40) / 100).toFixed(2));
  const score = Number((shape * 0.70 + pattern * 0.30).toFixed(3));
  const c = {
    rank: rank,
    piece_id: targetId,
    score: score,
    shape: shape,
    pattern: pattern,
    text: null,
    rmse_mm: Number((0.28 + ((h >> 8) % 25) / 100).toFixed(2)),
    contact_ratio: Number((0.45 + ((h >> 12) % 40) / 100).toFixed(2)),
    section_img: sectionImgFor(pieceId, targetId)
  };
  const pg = pairGlbFor(pieceId, targetId);
  if (pg) {
    c.pair_glb = pg;
    c.snap_anim = 'snap';
    c.match_node = 'match_lines';
    c.contact_node = 'contact_patch';
  }
  return c;
}

function buildMatchOutput(input) {
  const pieceId = String(input.piece_id || 'P03');
  const topk = Math.max(1, Math.min(10, Number(input.topk || 3)));
  const mode = input.mode === 'pair' || input.mode === 'library' ? input.mode : 'single';
  const elapsed = Math.floor(1800 + Math.random() * 2400);
  if (mode === 'pair') {
    const target = String(input.candidate_id || input.candidateId || '').trim();
    if (!target) {
      return { error: '双片互拼模式需要提供第二片的 candidate_id', code: 400 };
    }
    let c = staticCandidateFor(pieceId, target);
    if (!c) {
      const rev = staticCandidateFor(target, pieceId);
      if (rev) {
        c = rev;
        c.piece_id = target;
      }
    }
    if (!c) {
      c = synthCandidate(pieceId, target, 1);
    }
    c.rank = 1;
    return {
      piece_id: pieceId,
      mode: 'pair',
      candidate_id: target,
      generated_at: nowIso(),
      elapsed_ms: elapsed,
      candidates: [c]
    };
  }
  if (mode === 'library') {
    const libId = String(input.library_id || input.libraryId || '').trim();
    const lib = findLibrary(libId);
    if (!lib) {
      return { error: '数据库不存在：' + (libId || '(未选择)'), code: 404 };
    }
    const members = (lib.pieces || []).filter(function (p) { return p.piece_id !== pieceId; });
    if (members.length === 0) {
      return { error: '数据库「' + lib.name + '」里还没有其他可用碎片，请先导入模型', code: 400 };
    }
    const list = members.map(function (p) {
      let c = staticCandidateFor(pieceId, p.piece_id);
      if (!c) {
        const rev = staticCandidateFor(p.piece_id, pieceId);
        if (rev) {
          c = rev;
          c.piece_id = p.piece_id;
        }
      }
      if (!c) {
        c = synthCandidate(pieceId, p.piece_id, 0);
      }
      c.piece_id = p.piece_id;
      return c;
    });
    list.sort(function (a, b) { return b.score - a.score; });
    const top = list.slice(0, topk);
    top.forEach(function (c, i) { c.rank = i + 1; });
    return {
      piece_id: pieceId,
      mode: 'library',
      library_id: lib.id,
      library_name: lib.name,
      generated_at: nowIso(),
      elapsed_ms: elapsed,
      candidates: top
    };
  }
  const data = loadCandidates(pieceId);
  if (!data) {
    return { error: 'no mock data for ' + pieceId, code: 404 };
  }
  const out = JSON.parse(JSON.stringify(data));
  out.mode = 'single';
  out.elapsed_ms = elapsed;
  out.generated_at = nowIso();
  return out;
}

function rememberCandidates(out) {
  try {
    fs.mkdirSync(DYN_DIR, { recursive: true });
    fs.writeFileSync(path.join(DYN_DIR, `candidates_${out.piece_id}.json`), JSON.stringify(out, null, 2), 'utf8');
    // 匹配结果变了，旧的缓存 PDF 作废
    const cached = path.join(REPORT_DIR, 'cache', `${out.piece_id}.pdf`);
    if (fs.existsSync(cached)) {
      fs.unlinkSync(cached);
    }
  } catch (e) {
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
    job_key: '',
    piece_id: '',
    piece_name: '',
    started_at: '',
    updated_at: '',
    stage: 'idle',
    progress: 0,
    steps: emptySteps(),
    meta: null,
    candidates: [],
    elapsed_ms: 0,
    mode: '',
    library_id: '',
    library_name: '',
    pair: []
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

/** 同一个 X-Job-Id 的多步/多片请求归入同一场实时任务 */
function touchLive(req, pieceId) {
  const job = String((req.headers && req.headers['x-job-id']) || '').trim();
  if (job) {
    if (!live.id || live.job_key !== job) {
      beginLive();
      live.job_key = job;
    }
  } else if (!live.id) {
    beginLive();
  }
  if (pieceId) {
    setLivePiece(pieceId);
  }
}

function setLivePiece(pieceId) {
  live.piece_id = String(pieceId);
  live.piece_name = pieceDisplayName(live.piece_id);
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

function serveReportPdf(req, res, pieceId, fresh) {
  const piece = String(pieceId || '').trim();
  if (!/^[A-Za-z0-9_-]{1,32}$/.test(piece)) {
    sendJson(res, 400, { error: 'bad piece id' });
    return;
  }
  touchLive(req, piece);
  setLiveStep('report', 'run', null);
  broadcastLive();
  const cacheDir = path.join(REPORT_DIR, 'cache');
  fs.mkdirSync(cacheDir, { recursive: true });
  const out = path.join(cacheDir, piece + '.pdf');
  const sample = path.join(REPORT_DIR, piece + '.pdf');
  const meta = path.join(REPORT_DIR, piece + '.meta.json');
  const dynFile = path.join(DYN_DIR, `candidates_${piece}.json`);
  const hasDyn = fs.existsSync(dynFile);

  let file = '';
  if (!fresh && !hasDyn && fs.existsSync(sample)) {
    file = sample;                       // 预生成样例优先，现场演示更快
  } else if (!fresh && fs.existsSync(out)) {
    file = out;
  }
  if (!file) {
    let dataDir = MOCK_DIR;
    let args = [];
    if (hasDyn) {
      // 动态匹配结果：临时组装一个 data-dir 给报告生成器
      const dd = path.join(DYN_DIR, 'data_' + piece);
      fs.mkdirSync(dd, { recursive: true });
      fs.copyFileSync(dynFile, path.join(dd, `candidates_${piece}.json`));
      // 合并片名：内置 pieces.json + 当前数据库成员 + 本次两片/候选涉及的片号
      const merged = { pieces: [] };
      const seen = {};
      function addPiece(pid, name) {
        const key = String(pid || '').toUpperCase();
        if (!key || seen[key]) {
          return;
        }
        seen[key] = true;
        merged.pieces.push({ id: key, name: name || pieceDisplayName(key), candidates: 3 });
      }
      try {
        const pj = path.join(MOCK_DIR, 'pieces.json');
        if (fs.existsSync(pj)) {
          const basePieces = JSON.parse(fs.readFileSync(pj, 'utf8')).pieces || [];
          basePieces.forEach(function (p) { addPiece(p.id, p.name); });
        }
      } catch (e) {
      }
      addPiece(piece, pieceDisplayName(piece));
      try {
        const dynOut = JSON.parse(fs.readFileSync(dynFile, 'utf8'));
        (dynOut.candidates || []).forEach(function (c) { addPiece(c.piece_id, pieceDisplayName(c.piece_id)); });
      } catch (e) {
      }
      try {
        const lib = live && live.library_id ? findLibrary(live.library_id) : null;
        if (lib && lib.pieces) {
          lib.pieces.forEach(function (p) { addPiece(p.piece_id, p.name); });
        }
      } catch (e) {
      }
      fs.writeFileSync(path.join(dd, 'pieces.json'), JSON.stringify(merged, null, 2), 'utf8');
      dataDir = dd;
      args = [REPORT_PY, '--piece', piece, '--out', out, '--data-dir', dataDir, '--sections', SECTION_DIR];
    } else {
      args = [REPORT_PY, '--piece', piece, '--out', out, '--data-dir', dataDir];
    }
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
    res.writeHead(204, { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Methods': 'GET,POST,DELETE,OPTIONS', 'Access-Control-Allow-Headers': 'Content-Type, X-Job-Id' });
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
    if (BRIDGE) {
      boardRequest('GET', '/version', null, null, 4000).then(function (resp) {
        const b = bridgeJson(resp);
        sendJson(res, 200, {
          version: 'bridge-' + (b.version || '0.0.0'),
          name: 'shizhui-pc-bridge',
          bridge: true,
          board_url: BOARD_URL,
          board: b
        });
      }).catch(function () {
        sendJson(res, 200, {
          version: 'bridge-offline',
          name: 'shizhui-pc-bridge',
          bridge: true,
          board_url: BOARD_URL,
          board_online: false
        });
      });
      return;
    }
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

  /* ---------- 用户碎片数据库（方案 B） ---------- */
  if (req.method === 'GET' && p === '/libraries') {
    const data = readLibraries();
    sendJson(res, 200, { libraries: data.libraries.map(libraryPublic) });
    return;
  }
  if (req.method === 'POST' && p === '/libraries') {
    readJsonBody(req).then(function (input) {
      const name = String(input.name || '').trim();
      if (!name) {
        sendJson(res, 400, { error: '数据库名称不能为空' });
        return;
      }
      if (name.length > 40) {
        sendJson(res, 400, { error: '数据库名称不能超过 40 个字' });
        return;
      }
      const data = readLibraries();
      if (data.libraries.some(function (l) { return l.name === name; })) {
        sendJson(res, 409, { error: '同名数据库已存在' });
        return;
      }
      const lib = {
        id: 'lib_' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6),
        name: name,
        created_at: nowIso(),
        updated_at: nowIso(),
        pieces: []
      };
      data.libraries.unshift(lib);
      writeLibraries(data);
      sendJson(res, 200, libraryPublic(lib));
    }).catch(function () {
      sendJson(res, 400, { error: '请求解析失败' });
    });
    return;
  }
  const libMatch = /^\/libraries\/([A-Za-z0-9_-]{1,40})(?:\/(rename|pieces)(?:\/([A-Za-z0-9_-]{1,32}))?)?$/.exec(p);
  if (libMatch) {
    const libId = libMatch[1];
    const sub = libMatch[2] || '';
    const pieceIdInPath = libMatch[3] || '';
    const data = readLibraries();
    const lib = data.libraries.find(function (l) { return l.id === libId; });
    if (!lib) {
      sendJson(res, 404, { error: '数据库不存在' });
      return;
    }
    if (req.method === 'DELETE' && !sub) {
      data.libraries = data.libraries.filter(function (l) { return l.id !== libId; });
      writeLibraries(data);
      try {
        fs.rmSync(path.join(LIB_DIR, libId), { recursive: true, force: true });
      } catch (e) {
      }
      sendJson(res, 200, { ok: true });
      return;
    }
    if (req.method === 'POST' && sub === 'rename') {
      readJsonBody(req).then(function (input) {
        const name = String(input.name || '').trim();
        if (!name) {
          sendJson(res, 400, { error: '数据库名称不能为空' });
          return;
        }
        if (data.libraries.some(function (l) { return l.name === name && l.id !== libId; })) {
          sendJson(res, 409, { error: '同名数据库已存在' });
          return;
        }
        lib.name = name;
        lib.updated_at = nowIso();
        writeLibraries(data);
        sendJson(res, 200, libraryPublic(lib));
      });
      return;
    }
    if (req.method === 'POST' && sub === 'pieces' && !pieceIdInPath) {
      readBody(req, 100 * 1024 * 1024 + 1024 * 1024).then(function (buf) {
        const mp = parseMultipart(buf, req.headers['content-type']);
        if (!mp) {
          sendJson(res, 400, { error: 'multipart 解析失败' });
          return;
        }
        const file = mp.files.find(function (f) { return f.name === 'model' || /\.glb$/i.test(f.filename || ''); });
        if (!file) {
          sendJson(res, 400, { error: '缺少模型文件 model（.glb）' });
          return;
        }
        let meta = {};
        try {
          const metaText = mp.fields['meta'] || mp.fields['meta.json'] || '{}';
          meta = JSON.parse(metaText);
        } catch (e) {
          meta = {};
        }
        let pieceId = String(meta.piece_id || meta.pieceId || (file.filename || '').replace(/\.glb$/i, '')).trim();
        pieceId = pieceId.toUpperCase();
        if (!/^[A-Za-z0-9_-]{1,32}$/.test(pieceId)) {
          sendJson(res, 400, { error: '碎片片号不合法（只允许字母、数字、_、-）' });
          return;
        }
        const dir = path.join(LIB_DIR, libId);
        fs.mkdirSync(dir, { recursive: true });
        const filePath = path.join(dir, pieceId + '.glb');
        fs.writeFileSync(filePath, file.data);
        const entry = {
          piece_id: pieceId,
          name: String(meta.name || pieceId),
          origin: 'uploaded',
          size: file.data.length,
          imported_at: nowIso()
        };
        const finish = function (extra) {
          const idx = lib.pieces.findIndex(function (p) { return p.piece_id === pieceId; });
          if (idx >= 0) {
            lib.pieces[idx] = entry;
          } else {
            lib.pieces.push(entry);
          }
          lib.updated_at = nowIso();
          writeLibraries(data);
          sendJson(res, 200, Object.assign({ ok: true, piece: entry, library: libraryPublic(lib) }, extra || {}));
        };
        if (BRIDGE) {
          // 桥接模式：模型还要上传到板端并完成断口分割，库内比对才能命中
          syncLibraryPieceToBoard(pieceId, file.data, entry.name).then(function () {
            finish({ board_synced: true });
          }).catch(function (err) {
            try {
              fs.unlinkSync(filePath);
            } catch (e) {
            }
            sendJson(res, 502, { error: '板端同步失败：' + (err && err.message ? err.message : String(err)) });
          });
        } else {
          finish(null);
        }
      }).catch(function () {
        sendJson(res, 400, { error: '模型上传失败或文件过大' });
      });
      return;
    }
    if (req.method === 'DELETE' && sub === 'pieces' && pieceIdInPath) {
      const idx = lib.pieces.findIndex(function (p) { return p.piece_id === pieceIdInPath; });
      if (idx < 0) {
        sendJson(res, 404, { error: '碎片不在该数据库中' });
        return;
      }
      lib.pieces.splice(idx, 1);
      lib.updated_at = nowIso();
      writeLibraries(data);
      try {
        fs.unlinkSync(path.join(LIB_DIR, libId, pieceIdInPath + '.glb'));
      } catch (e) {
      }
      sendJson(res, 200, { ok: true, library: libraryPublic(lib) });
      return;
    }
  }
  if (req.method === 'GET' && p.startsWith('/library-models/')) {
    const parts = p.split('/').filter(Boolean);
    if (parts.length === 3) {
      const libId = parts[1];
      const fname = parts[2];
      const pieceId = fname.replace(/\.glb$/i, '');
      const lib = findLibrary(libId);
      const piece = lib && (lib.pieces || []).find(function (p) { return p.piece_id === pieceId; });
      if (piece) {
        if (piece.origin === 'builtin') {
          serveStatic(res, MODELS_DIR, 'piece.glb');
        } else {
          serveStatic(res, LIB_DIR, libId + '/' + fname);
        }
        return;
      }
    }
    sendJson(res, 404, { error: 'model not found' });
    return;
  }

  if (req.method === 'GET' && p.startsWith('/assets/')) {
    if (BRIDGE) {
      // 板端 section_img / pair_glb 都相对 data 目录，直接代理板端的 /assets/
      boardRequest('GET', p, null, null, 120000).then(function (resp) {
        if (resp.status === 200) {
          res.writeHead(200, {
            'Content-Type': resp.headers['content-type'] || 'application/octet-stream',
            'Content-Length': resp.body.length,
            'Cache-Control': 'no-cache',
            'Access-Control-Allow-Origin': '*'
          });
          res.end(resp.body);
        } else {
          serveSection(res, p);
        }
      }).catch(function () {
        serveSection(res, p);
      });
      return;
    }
    serveSection(res, p);
    return;
  }

  if (req.method === 'POST' && p === '/match') {
    let body = '';
    req.on('data', function (chunk) { body += chunk; });
    req.on('end', function () {
      let input = {};
      try {
        input = JSON.parse(body || '{}');
      } catch (e) {
        input = {};
      }
      if (BRIDGE) {
        bridgeMatch(req, res, input);
        return;
      }
      const pieceId = String(input.piece_id || 'P03');
      const out = buildMatchOutput(input);
      if (out.error) {
        sendJson(res, out.code || 400, { error: out.error });
        return;
      }
      rememberCandidates(out);
      touchLive(req, pieceId);
      live.mode = out.mode || 'single';
      live.library_id = out.library_id || '';
      live.library_name = out.library_name || '';
      live.pair = out.mode === 'pair' && out.candidate_id ? [pieceId, out.candidate_id] : [];
      live.candidates = out.candidates;
      live.elapsed_ms = out.elapsed_ms;
      setLiveStep('match', 'ok', {
        elapsed_ms: out.elapsed_ms,
        generated_at: out.generated_at,
        mode: live.mode,
        library_id: live.library_id,
        library_name: live.library_name,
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
    const chunks = [];
    let requestBytes = 0;
    req.on('data', function (chunk) { requestBytes += chunk.length; chunks.push(chunk); });
    req.on('end', function () {
      if (BRIDGE) {
        bridgeQuality(req, res, Buffer.concat(chunks));
        return;
      }
      const result = { pass: true, reason: '', suggestion: '', n_frames: 38 };
      if (String(req.headers['x-job-id'] || '').trim()) {
        touchLive(req);
      } else {
        beginLive();
      }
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
      if (BRIDGE) {
        bridgeUpload(req, res, buf);
        return;
      }
      const meta = parseUploadMeta(buf, req.headers['content-type']);
      let pieceId = meta && meta.piece_id ? String(meta.piece_id) : '';
      if (!pieceId) {
        const m = /"piece_id"\s*:\s*"([^"]+)"/.exec(buf.toString('latin1'));
        pieceId = m ? m[1] : 'P03';
      }
      touchLive(req, pieceId);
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
      if (BRIDGE) {
        bridgeFracture(req, res, body);
        return;
      }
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
      touchLive(req, pieceId);
      setLiveStep('fracture', 'ok', result);
      broadcastLive();
      sendJson(res, 200, result);
    });
    return;
  }
  if (req.method === 'GET' && p === '/report/pdf') {
    const piece = url.searchParams.get('piece_id') || url.searchParams.get('piece') || 'P03';
    if (BRIDGE) {
      bridgeReportPdf(req, res, piece, url.searchParams.get('fresh') === '1');
      return;
    }
    serveReportPdf(req, res, piece, url.searchParams.get('fresh') === '1');
    return;
  }
  if (req.method === 'GET' && p === '/report') {
    const pieceId = url.searchParams.get('piece_id') || 'P03';
    if (BRIDGE) {
      bridgeReportText(req, res, pieceId);
      return;
    }
    const data = loadLatestCandidates(pieceId);
    const top = data && data.candidates && data.candidates[0] ? data.candidates[0] : null;
    touchLive(req, pieceId);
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
  if (BRIDGE) {
    console.log('  桥接板端: ' + BOARD_URL + '（电脑重建: ' + (RECON_MODE === 'off' ? '关闭' : 'auto/require') +
      '，数据目录: ' + PC_DATA_DIR + '）');
    console.log('  提示：手机上传的模型会转给板端；若开启电脑重建，视频转交板端前会先在电脑做 COLMAP 重建');
  } else {
    console.log('  当前为演示模式（未设置 BOARD_URL）；设置 BOARD_URL 可桥接板端算法');
  }
  console.log('  Ctrl+C 停止');
  console.log('');
});
