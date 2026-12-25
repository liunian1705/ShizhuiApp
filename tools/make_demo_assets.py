"""生成手机端演示用的"两片拼合"离线资产（合成数据，不是真实配准结果）。

产物：
- entry/src/main/resources/rawfile/models/pairs/<piece>-<candidate>.glb
    两片互补几何（由 piece.glb 按波浪断口切分）、最终位姿、snap 动画、
    match_lines（橙色匹配线圆柱条）、contact_patch（半透明蓝色接触带）。
- entry/src/main/resources/rawfile/audio/snap.wav
- 更新 rawfile/mock/candidates_*.json 的可选字段：
    pair_glb / snap_anim / match_node / contact_node

运行：python tools/make_demo_assets.py
"""
import json
import math
import os
import struct
import wave

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RAW = os.path.join(ROOT, 'entry', 'src', 'main', 'resources', 'rawfile')
PIECE_GLB = os.path.join(RAW, 'models', 'piece.glb')
PAIRS_DIR = os.path.join(RAW, 'models', 'pairs')
AUDIO_DIR = os.path.join(RAW, 'audio')
MOCK_DIR = os.path.join(RAW, 'mock')

SNAP_ANIM = 'snap'
MATCH_NODE = 'match_lines'
CONTACT_NODE = 'contact_patch'

VARIANTS = [
    {'angle': 24.0, 'offset': [0.30, 0.16, 0.06], 'cut': -0.02, 'amp': 0.045, 'freq': 8.0, 'amp2': 0.015, 'freq2': 12.0},
    {'angle': 32.0, 'offset': [0.38, 0.10, 0.04], 'cut': 0.03, 'amp': 0.060, 'freq': 9.0, 'amp2': 0.020, 'freq2': 14.0},
    {'angle': 40.0, 'offset': [0.22, 0.24, 0.08], 'cut': -0.05, 'amp': 0.050, 'freq': 7.0, 'amp2': 0.018, 'freq2': 10.0},
]


def read_piece():
    data = open(PIECE_GLB, 'rb').read()
    magic, _version, total = struct.unpack_from('<4sII', data, 0)
    assert magic == b'glTF'
    off = 12
    chunks = {}
    while off < total:
        clen, ctype = struct.unpack_from('<I4s', data, off)
        off += 8
        chunks[ctype] = data[off:off + clen]
        off += clen
    gltf = json.loads(chunks[b'JSON'].decode('utf-8'))
    binary = chunks[b'BIN\x00']
    prim = gltf['meshes'][0]['primitives'][0]

    def read_accessor(idx, dtype):
        acc = gltf['accessors'][idx]
        bv = gltf['bufferViews'][acc['bufferView']]
        comps = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}[acc['type']]
        start = bv.get('byteOffset', 0) + acc.get('byteOffset', 0)
        arr = np.frombuffer(binary, dtype=dtype, count=acc['count'] * comps, offset=start).reshape(acc['count'], comps)
        return arr.copy()

    pos = read_accessor(prim['attributes']['POSITION'], np.float32)
    nrm = read_accessor(prim['attributes']['NORMAL'], np.float32)
    idx = read_accessor(prim['indices'], np.uint32).reshape(-1, 3)
    return pos, nrm, idx


class GlbBuilder:
    COMP = {'f32': 5126, 'u32': 5125, 'u16': 5123}
    SIZE = {'f32': 4, 'u32': 4, 'u16': 2}

    def __init__(self):
        self.bin = bytearray()
        self.views = []
        self.accessors = []

    def view(self, arr, target=None):
        raw = np.ascontiguousarray(arr).tobytes()
        while len(self.bin) % 4:
            self.bin.append(0)
        off = len(self.bin)
        self.bin += raw
        v = {'buffer': 0, 'byteOffset': off, 'byteLength': len(raw)}
        if target is not None:
            v['target'] = target
        self.views.append(v)
        return len(self.views) - 1

    def accessor(self, arr, atype, ctype, target=None, minmax=False):
        arr = np.ascontiguousarray(arr)
        bv = self.view(arr, target)
        comps = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}[atype]
        flat = arr.reshape(-1, comps)
        acc = {
            'bufferView': bv,
            'componentType': self.COMP[ctype],
            'count': int(flat.shape[0]),
            'type': atype,
        }
        if minmax:
            acc['min'] = [float(x) for x in flat.min(axis=0)]
            acc['max'] = [float(x) for x in flat.max(axis=0)]
        self.accessors.append(acc)
        return len(self.accessors) - 1

    def build(self, gltf):
        while len(self.bin) % 4:
            self.bin.append(0)
        gltf['bufferViews'] = self.views
        gltf['accessors'] = self.accessors
        gltf['buffers'] = [{'byteLength': len(self.bin)}]
        js = json.dumps(gltf, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
        while len(js) % 4:
            js += b' '
        total = 12 + 8 + len(js) + 8 + len(self.bin)
        out = bytearray()
        out += struct.pack('<4sII', b'glTF', 2, total)
        out += struct.pack('<I4s', len(js), b'JSON') + js
        out += struct.pack('<I4s', len(self.bin), b'BIN\x00') + bytes(self.bin)
        return bytes(out)


def normalize(v):
    n = float(np.linalg.norm(v))
    return v / n if n > 1e-9 else v


def add_prism(pos, nrm, idx, center, u, v, w, hl, hv, hw):
    """长方体条（去掉两端封口），四侧面各自独立顶点以获得正确法线。"""
    faces = [
        (v, hv, u, hl, w, hw),      # +v 面
        (-v, hv, u, hl, w, hw),     # -v 面
        (w, hw, u, hl, v, hv),      # +w 面
        (-w, hw, u, hl, v, hv),     # -w 面
    ]
    for fn, fhalf, axis_a, a_half, axis_b, b_half in faces:
        base = len(pos)
        for s1, s2 in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
            p = center + axis_a * (s1 * a_half) + axis_b * (s2 * b_half) + fn * fhalf
            pos.append(p)
            nrm.append(fn)
        idx.extend([base, base + 1, base + 2, base, base + 2, base + 3])


def build_pair(piece_id, cand_id, rank, pos, nrm, tris):
    var = VARIANTS[(rank - 1) % len(VARIANTS)]
    seed = (sum(ord(c) for c in piece_id + cand_id)) % 17
    phase = seed * 0.37
    phase2 = (seed * 0.73) % 2.3

    xmin, xmax = float(pos[:, 0].min()), float(pos[:, 0].max())
    cutx = xmin + (xmax - xmin) * 0.52 + var['cut']

    def cut_line(y, z):
        return cutx + var['amp'] * np.sin(var['freq'] * y + phase) + var['amp2'] * np.sin(var['freq2'] * z + phase2)

    cent = pos[tris].mean(axis=1)
    side = cent[:, 0] < cut_line(cent[:, 1], cent[:, 2])
    src_tris = tris[side]
    cand_tris = tris[~side]

    # 断口边界：两侧三角形共享的边
    edge_sides = {}
    for ti in range(len(tris)):
        t = tris[ti]
        s = bool(side[ti])
        for a, b in ((t[0], t[1]), (t[1], t[2]), (t[2], t[0])):
            key = (int(min(a, b)), int(max(a, b)))
            edge_sides.setdefault(key, set()).add(s)
    seam = [k for k, ss in edge_sides.items() if len(ss) > 1]

    line_pos, line_nrm, line_idx = [], [], []
    patch_pos, patch_nrm, patch_idx = [], [], []
    for a, b in seam:
        pa, pb = pos[a].astype(np.float64), pos[b].astype(np.float64)
        d = pb - pa
        length = float(np.linalg.norm(d))
        if length < 1e-6:
            continue
        u = d / length
        n = normalize(nrm[a].astype(np.float64) + nrm[b].astype(np.float64))
        if np.linalg.norm(n) < 1e-6:
            n = normalize(np.array([0.0, 0.0, 1.0]))
        p = np.cross(n, u)
        if np.linalg.norm(p) < 1e-6:
            continue
        p = normalize(p)
        n = normalize(np.cross(u, p)) * (1.0 if np.dot(np.cross(u, p), n) >= 0 else -1.0)
        mid = (pa + pb) * 0.5

        add_prism(line_pos, line_nrm, line_idx, mid + n * 0.008, u, p, n, length * 0.53, 0.006, 0.004)

        base = len(patch_pos)
        w = 0.055
        for su, sv in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
            patch_pos.append(mid + u * (su * length * 0.52) + p * (sv * w * 0.5) + n * 0.003)
            patch_nrm.append(n)
        patch_idx.extend([base, base + 1, base + 2, base, base + 2, base + 3])

    all_edges = [e for e in edge_sides.keys() if len(edge_sides[e]) > 1]
    if not seam:
        print(f'  WARN {piece_id}-{cand_id}: no seam edges')

    # 候选片姿态：先绕 Z 轴旋转+平移，再吸附回原位
    theta = math.radians(var['angle'])
    cand_verts = np.unique(cand_tris.reshape(-1))
    c = pos[cand_verts].astype(np.float64).mean(axis=0)
    cx, cy = float(c[0]), float(c[1])
    cos_t, sin_t = math.cos(theta), math.sin(theta)
    rx = (cos_t * cx - sin_t * cy)
    ry = (sin_t * cx + cos_t * cy)
    tpre = [float(cx - rx + var['offset'][0]), float(cy - ry + var['offset'][1]), float(var['offset'][2])]

    times = [0.0, 0.16, 0.28, 0.36, 0.45]
    ease = [0.0, 0.55, 0.88, 1.0, 1.0]
    trans = []
    rots = []
    for s in ease:
        rem = 1.0 - s
        trans.append([tpre[0] * rem, tpre[1] * rem, tpre[2] * rem])
        ang = theta * rem
        rots.append([0.0, 0.0, math.sin(ang * 0.5), math.cos(ang * 0.5)])

    b = GlbBuilder()
    pos_acc = b.accessor(pos, 'VEC3', 'f32', 34962, minmax=True)
    nrm_acc = b.accessor(nrm, 'VEC3', 'f32', 34962)
    src_idx_acc = b.accessor(src_tris.reshape(-1), 'SCALAR', 'u32', 34963)
    cand_idx_acc = b.accessor(cand_tris.reshape(-1), 'SCALAR', 'u32', 34963)
    line_pos_acc = b.accessor(np.array(line_pos, dtype=np.float32), 'VEC3', 'f32', 34962)
    line_nrm_acc = b.accessor(np.array(line_nrm, dtype=np.float32), 'VEC3', 'f32', 34962)
    line_idx_acc = b.accessor(np.array(line_idx, dtype=np.uint32), 'SCALAR', 'u32', 34963)
    patch_pos_acc = b.accessor(np.array(patch_pos, dtype=np.float32), 'VEC3', 'f32', 34962)
    patch_nrm_acc = b.accessor(np.array(patch_nrm, dtype=np.float32), 'VEC3', 'f32', 34962)
    patch_idx_acc = b.accessor(np.array(patch_idx, dtype=np.uint32), 'SCALAR', 'u32', 34963)
    time_acc = b.accessor(np.array(times, dtype=np.float32), 'SCALAR', 'f32', minmax=True)
    trans_acc = b.accessor(np.array(trans, dtype=np.float32), 'VEC3', 'f32')
    rot_acc = b.accessor(np.array(rots, dtype=np.float32), 'VEC4', 'f32')

    gltf = {
        'asset': {'version': '2.0', 'generator': 'shizhui-pair-builder'},
        'scene': 0,
        'scenes': [{'name': 'pair', 'nodes': [0]}],
        'nodes': [
            {'name': 'pair_root', 'children': [1, 2, 3, 4]},
            {'name': 'piece_src', 'mesh': 0},
            {'name': 'piece_cand', 'mesh': 1},
            {'name': MATCH_NODE, 'mesh': 2},
            {'name': CONTACT_NODE, 'mesh': 3},
        ],
        'meshes': [
            {'name': 'piece_src', 'primitives': [{'attributes': {'POSITION': pos_acc, 'NORMAL': nrm_acc}, 'indices': src_idx_acc, 'material': 0}]},
            {'name': 'piece_cand', 'primitives': [{'attributes': {'POSITION': pos_acc, 'NORMAL': nrm_acc}, 'indices': cand_idx_acc, 'material': 1}]},
            {'name': MATCH_NODE, 'primitives': [{'attributes': {'POSITION': line_pos_acc, 'NORMAL': line_nrm_acc}, 'indices': line_idx_acc, 'material': 2}]},
            {'name': CONTACT_NODE, 'primitives': [{'attributes': {'POSITION': patch_pos_acc, 'NORMAL': patch_nrm_acc}, 'indices': patch_idx_acc, 'material': 3}]},
        ],
        'materials': [
            {'name': 'mat_piece_src', 'doubleSided': True, 'pbrMetallicRoughness': {'baseColorFactor': [0.72, 0.45, 0.31, 1.0], 'metallicFactor': 0.0, 'roughnessFactor': 0.85}},
            {'name': 'mat_piece_cand', 'doubleSided': True, 'pbrMetallicRoughness': {'baseColorFactor': [0.60, 0.36, 0.24, 1.0], 'metallicFactor': 0.0, 'roughnessFactor': 0.85}},
            {'name': 'mat_match_line', 'doubleSided': True, 'pbrMetallicRoughness': {'baseColorFactor': [1.0, 0.62, 0.12, 1.0], 'metallicFactor': 0.0, 'roughnessFactor': 0.4}, 'emissiveFactor': [0.9, 0.42, 0.05]},
            {'name': 'mat_contact_patch', 'doubleSided': True, 'alphaMode': 'BLEND', 'pbrMetallicRoughness': {'baseColorFactor': [0.25, 0.55, 1.0, 0.38], 'metallicFactor': 0.0, 'roughnessFactor': 0.6}, 'emissiveFactor': [0.05, 0.12, 0.3]},
        ],
        'animations': [
            {
                'name': SNAP_ANIM,
                'channels': [
                    {'sampler': 0, 'target': {'node': 2, 'path': 'translation'}},
                    {'sampler': 1, 'target': {'node': 2, 'path': 'rotation'}},
                ],
                'samplers': [
                    {'input': time_acc, 'output': trans_acc, 'interpolation': 'LINEAR'},
                    {'input': time_acc, 'output': rot_acc, 'interpolation': 'LINEAR'},
                ],
            }
        ],
    }
    data = b.build(gltf)
    out = os.path.join(PAIRS_DIR, f'{piece_id}-{cand_id}.glb')
    os.makedirs(PAIRS_DIR, exist_ok=True)
    open(out, 'wb').write(data)
    n_src = len(src_tris)
    n_cand = len(cand_tris)
    print(f'  {piece_id}-{cand_id}.glb  {len(data)}B  tris {n_src}+{n_cand}  seam {len(seam)}  prep {tpre}')
    return out


def make_sound(path):
    sr = 44100
    duration = 0.32
    n = int(sr * duration)
    t = np.arange(n) / sr
    x = np.zeros(n)
    rng = np.random.RandomState(7)

    def hit(t0, gain):
        m = t >= t0
        tt = t[m] - t0
        env = np.exp(-tt / 0.022)
        tone = (0.55 * np.sin(2 * math.pi * 2100 * tt)
                + 0.45 * np.sin(2 * math.pi * 1280 * tt)
                + 0.35 * np.sin(2 * math.pi * 640 * tt)) * env
        thud = 0.5 * np.sin(2 * math.pi * 180 * tt) * np.exp(-tt / 0.045)
        click = 0.3 * rng.randn(tt.size) * np.exp(-tt / 0.004)
        x[m] += gain * (tone + thud + click)

    hit(0.0, 0.85)
    hit(0.105, 0.55)
    fade = np.clip((duration - t) / 0.05, 0.0, 1.0)
    x *= fade
    peak = float(np.max(np.abs(x))) or 1.0
    x = x / peak * 0.72
    pcm = (x * 32767).astype(np.int16)
    os.makedirs(AUDIO_DIR, exist_ok=True)
    with wave.open(path, 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(pcm.tobytes())
    print(f'  audio {path} {n * 2}B')


def update_mock(piece_id, cands):
    path = os.path.join(MOCK_DIR, f'candidates_{piece_id}.json')
    data = json.load(open(path, encoding='utf-8'))
    for c in data['candidates']:
        cid = c['piece_id']
        c['pair_glb'] = f'models/pairs/{piece_id}-{cid}.glb'
        c['snap_anim'] = SNAP_ANIM
        c['match_node'] = MATCH_NODE
        c['contact_node'] = CONTACT_NODE
    data['model_notice'] = '演示拼合模型为合成数据，不代表真实配准精度'
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write('\n')
    print(f'  mock updated: candidates_{piece_id}.json')


def main():
    pos, nrm, tris = read_piece()
    mock_sets = {}
    for name in ('candidates_P03.json', 'candidates_P07.json', 'candidates_P01.json'):
        data = json.load(open(os.path.join(MOCK_DIR, name), encoding='utf-8'))
        mock_sets[data['piece_id']] = [c['piece_id'] for c in data['candidates']]

    for pid, cands in mock_sets.items():
        for i, cid in enumerate(cands):
            build_pair(pid, cid, i + 1, pos, nrm, tris)
        update_mock(pid, cands)

    make_sound(os.path.join(AUDIO_DIR, 'snap.wav'))


if __name__ == '__main__':
    main()
