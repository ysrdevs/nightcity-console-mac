#!/usr/bin/env python3
"""Port NightCity Console's cyberpunk2077_addresses.json from game 2.5.0 to 2.5.1.

Text addresses: masked arm64 instruction matching (PC-relative operands wildcarded).
Data addresses: follow adrp+add / adrp+ldr references from matched code.
"""
import json, struct, sys, collections
import numpy as np

OLD, NEW, DB, OUT = sys.argv[1:5]


def segments(path):
    data = open(path, 'rb').read()
    magic, cpu, sub, ftype, ncmds, szcmds, flags, _ = struct.unpack_from('<IiiIIIII', data, 0)
    assert magic == 0xFEEDFACF
    off = 32
    segs, uuid = {}, None
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', data, off)
        if cmd == 0x19:
            name = data[off + 8:off + 24].rstrip(b'\0').decode()
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from('<QQQQ', data, off + 24)
            nsects = struct.unpack_from('<I', data, off + 64)[0]
            sects = {}
            so = off + 72
            for _ in range(nsects):
                sn = data[so:so + 16].rstrip(b'\0').decode()
                addr, ssize = struct.unpack_from('<QQ', data, so + 32)
                sfo = struct.unpack_from('<I', data, so + 48)[0]
                sects[sn] = (addr, ssize, sfo)
                so += 80
            segs[name] = dict(vmaddr=vmaddr, vmsize=vmsize, fileoff=fileoff, filesize=filesize, sects=sects)
        elif cmd == 0x1B:
            u = data[off + 8:off + 24].hex().upper()
            uuid = f'{u[:8]}-{u[8:12]}-{u[12:16]}-{u[16:20]}-{u[20:]}'
        off += size
    return data, segs, uuid


def mask(w):
    m = w.copy()
    is_b = (w & 0x7C000000) == 0x14000000
    m[is_b] &= 0xFC000000
    is_adr = (w & 0x1F000000) == 0x10000000
    m[is_adr] &= 0x9F00001F
    is_ldrlit = (w & 0x3B000000) == 0x18000000
    m[is_ldrlit] &= 0xFF00001F
    prev_adrp = np.zeros(len(w), bool)
    prev_adrp[1:] = ((w[:-1] & 0x9F000000) == 0x90000000)
    is_addimm = (w & 0x7F800000) == 0x11000000
    is_ldst = (w & 0x3B000000) == 0x39000000
    sel = prev_adrp & (is_addimm | is_ldst)
    m[sel] &= ~np.uint32(0x003FFC00)
    return m


class Image:
    def __init__(self, path):
        self.data, self.segs, self.uuid = segments(path)
        t = self.segs['__TEXT']
        self.base = t['vmaddr']
        addr, size, fo = t['sects']['__text']
        self.text_rva = addr - self.base
        self.w = np.frombuffer(self.data, dtype='<u4', count=size // 4, offset=fo)
        self.m = mask(self.w)

    def idx(self, rva):
        return (rva - self.text_rva) // 4

    def rva(self, idx):
        return self.text_rva + idx * 4

    def in_text(self, rva):
        return self.text_rva <= rva < self.text_rva + len(self.w) * 4 and rva % 4 == 0

    def refs(self):
        """rva of every adrp+add / adrp+ldr(unsigned) pair -> (site idx array, target rva array)."""
        w = self.w
        a, b = w[:-1], w[1:]
        is_adrp = (a & 0x9F000000) == 0x90000000
        rd = a & 0x1F
        immlo = (a >> 29) & 3
        immhi = (a >> 5) & 0x7FFFF
        imm = ((immhi << 2) | immlo).astype(np.int64)
        imm = np.where(imm & (1 << 20), imm - (1 << 21), imm)
        pc = (np.arange(len(a), dtype=np.int64) * 4 + self.text_rva + self.base)
        page = (pc & ~0xFFF) + (imm << 12)
        rn = (b >> 5) & 0x1F
        add = ((b & 0xFFC00000) == 0x91000000) & (rn == rd)
        addv = ((b >> 10) & 0xFFF).astype(np.int64)
        ldr = ((b & 0x3B000000) == 0x39000000) & (rn == rd)
        size = (b >> 30) & 3
        isvec = (b >> 26) & 1
        opc = (b >> 22) & 3
        scale = np.where((isvec == 1) & (opc >= 2), 4, size).astype(np.int64)
        ldv = ((b >> 10) & 0xFFF).astype(np.int64) << scale
        tgt = np.where(add, page + addv, page + ldv) - self.base
        sel = is_adrp & (add | ldr)
        return np.nonzero(sel)[0], tgt[sel]


def find(old, new, rva, hint=None):
    """Return (new_rva, how) or (None, why)."""
    i = old.idx(rva)
    best = None
    for n in (12, 16, 24, 32, 48, 64, 96, 128, 192, 256):
        pat = old.m[i:i + n]
        if len(pat) < n:
            break
        cand = np.nonzero(new.m[:len(new.m) - n] == pat[0])[0]
        for k in range(1, n):
            if len(cand) == 0:
                break
            cand = cand[new.m[cand + k] == pat[k]]
        if len(cand) == 1:
            return new.rva(int(cand[0])), f'unique@{n}'
        if len(cand) == 0:
            break
        best = cand
    if best is not None and hint is not None:
        want = rva + hint
        d = np.abs(new.text_rva + best * 4 - want)
        j = int(np.argmin(d))
        if d[j] <= 0x400 and (len(d) == 1 or np.partition(d, 1)[1] > d[j] + 0x1000):
            return new.rva(int(best[j])), f'hint({len(best)} cands)'
    return None, ('ambiguous' if best is not None else 'nomatch')


def main():
    old, new = Image(OLD), Image(NEW)
    db = json.load(open(DB))
    assert db['uuid'] == old.uuid, (db['uuid'], old.uuid)
    segname = {1: '__TEXT', 2: '__DATA_CONST', 3: '__DATA'}
    entries = db['Addresses']
    text = [(e, int(e['offset'].split(':')[1], 16)) for e in entries if e.get('verified') and e['offset'].startswith('1:')]
    result, report = {}, []
    # pass 1: unique matches
    deltas = []
    pending = []
    for e, rva in text:
        if not old.in_text(rva):
            pending.append((e, rva, 'not-in-__text'))
            continue
        nr, how = find(old, new, rva)
        if nr is None:
            pending.append((e, rva, how))
        else:
            result[e['hash']] = (1, nr, how)
            deltas.append((rva, nr - rva))
    deltas.sort()
    dr = np.array([d[0] for d in deltas]); dd = np.array([d[1] for d in deltas])

    def hint_for(rva):
        j = int(np.argmin(np.abs(dr - rva)))
        return int(dd[j])

    # pass 2: neighbours' delta as hint
    still = []
    for e, rva, why in pending:
        if why == 'not-in-__text':
            still.append((e, rva, why)); continue
        nr, how = find(old, new, rva, hint_for(rva))
        if nr is None:
            # last resort: same local delta if masked prologue (8 instrs) agrees there
            h = hint_for(rva)
            ni, oi = new.idx(rva + h), old.idx(rva)
            if 0 <= ni < len(new.m) - 8 and np.array_equal(new.m[ni:ni + 8], old.m[oi:oi + 8]):
                nr, how = rva + h, 'delta+prologue8'
        if nr is None:
            still.append((e, rva, how))
        else:
            result[e['hash']] = (1, nr, how)

    # data addresses via code references
    osites, otgt = old.refs()
    nsites, ntgt = new.refs()
    nmap = dict(zip(nsites.tolist(), ntgt.tolist()))
    for e in entries:
        if not e.get('verified') or e['offset'].startswith('1:'):
            continue
        seg, off = e['offset'].split(':'); seg = int(seg); off = int(off, 16)
        orva = old.segs[segname[seg]]['vmaddr'] - old.base + off
        sites = osites[otgt == orva]
        votes = collections.Counter()
        for s in sites[:400].tolist():
            # locate the referencing code in new: match a window around the site
            for back in (8, 4, 0):
                st = s - back
                nr, how = find(old, new, old.rva(st), hint_for(old.rva(st)))
                if nr is not None:
                    ns = new.idx(nr) + back
                    if ns in nmap:
                        votes[nmap[ns]] += 1
                    break
        if votes:
            (tgt, cnt), = votes.most_common(1)
            total = sum(votes.values())
            nseg = None
            for sidx, sn in segname.items():
                sg = new.segs[sn]
                if sg['vmaddr'] - new.base <= tgt < sg['vmaddr'] - new.base + sg['vmsize']:
                    nseg = sidx
            if nseg is not None and cnt * 10 >= total * 8:
                result[e['hash']] = (nseg, tgt - (new.segs[segname[nseg]]['vmaddr'] - new.base), f'xref {cnt}/{total} of {len(sites)}')
                continue
            still.append((e, off, f'data votes {votes.most_common(3)}'))
        else:
            still.append((e, off, f'data no-xref ({len(sites)} sites)'))

    out = dict(db)
    out['uuid'] = new.uuid
    out['game_version'] = '2.5.1'
    how_count = collections.Counter()
    for e in out['Addresses']:
        if e['hash'] in result:
            seg, off, how = result[e['hash']]
            e['offset'] = f'{seg}:0x{off:X}'
            how_count[how.split('(')[0].split(' ')[0]] += 1
        elif e.get('verified'):
            e['verified'] = False
            e['ported'] = 'FAILED'
    json.dump(out, open(OUT, 'w'), indent=1)
    print('old uuid', old.uuid, 'new uuid', new.uuid)
    print('resolved', len(result), 'of', sum(1 for e in entries if e.get('verified')))
    print(how_count)
    print('delta range', int(dd.min()), int(dd.max()), 'distinct', len(set(dd.tolist())))
    for e, rva, why in still:
        print('UNRESOLVED', e['hash'], e.get('name', ''), e['offset'], why)
    json.dump({h: [s, hex(o), how] for h, (s, o, how) in result.items()}, open(OUT + '.report.json', 'w'), indent=1)


main()
