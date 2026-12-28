#!/usr/bin/env python3
# LogicBridge: Metal AIR (the LLVM bitcode inside a .metallib) -> HLSL Shader Model 5.0, for the Metal layer on Direct3D 11.
#
# Usage: air2hlsl.py <file.metallib> <out-dir>
# Writes, per function of the library: <name>.hlsl and <name>.json (stage, entry point, resource bindings, inline sampler
# states, the interface between vertex and fragment stage). The library is identified by the SHA-1 of its bytes; the
# runtime (Metal.framework of LogicBridge) finds the translation under <cache>/<sha1>/.
#
# Reading the bitcode: llvmlite (LLVM's own bitcode reader). The translation works on the textual IR of each function.
# Binding model (also in Metal.framework and runtime/lb_gpu.hpp):
#   [[buffer(n)]]  -> ByteAddressBuffer  t(16 + n)   (Metal buffers are raw memory: structs are read at byte offsets)
#   [[texture(n)]] -> Texture2D<float4>  t(n)        (n < 16)
#   [[sampler(n)]] -> SamplerState       s(n)        (n < 12)
#   constexpr sampler k (inline in the shader) -> s(15 - k), its state in the JSON
#   function constant n -> the macro MTL_FC_n, which Metal.framework defines in front of the text (its list in the JSON)
#   depth2d / depth2d_ms -> Texture2D<float> / Texture2DMS<float>
# Branches: blocks without loops become nested ifs (phi: a variable set at the end of each branch). Functions of the module
# itself are written out at the call.
# AIR's constexpr sampler encoding follows the field table measured by the metal2vulkan project
# (crates/metal2vulkan-air/src/abi/sampler.rs, GPL-2.0-or-later OR LGPL-3.0-or-later).
#
# What is not translated is refused with a message naming the construct (no approximations).
import hashlib, json, os, re, struct, sys

import llvmlite.binding as llvm


class Refuse(Exception):
    pass


# ---------------------------------------------------------------------------------------------------------- types
def split_top(s, sep=','):
    out, depth, cur = [], 0, ''
    quoted = escaped = False
    for ch in s:
        if quoted:
            cur += ch
            if ch == '"' and not escaped:
                quoted = False
            escaped = ch == '\\' and not escaped
            continue
        if ch == '"':
            quoted = True
        elif ch in '<{[(':
            depth += 1
        elif ch in '>}])':
            depth -= 1
        if ch == sep and depth == 0:
            out.append(cur.strip()); cur = ''
        else:
            cur += ch
    if cur.strip():
        out.append(cur.strip())
    return out


class Types:
    def __init__(self, text):
        self.structs = {}
        for m in re.finditer(r'^(%(?:"(?:[^"\\]|\\.)*"|[\w.$-]+)) = type (<?\{.*\}>?)\s*$', text, re.M):
            self.structs[m.group(1)] = m.group(2)

    def resolve(self, t):
        t = t.strip()
        return self.structs.get(t, t)

    def layout(self, t):
        """(size, align) in bytes of an LLVM type, with AIR's datalayout (vectors of 3 are 16 bytes)."""
        t = self.resolve(t)
        scalars = {'float': (4, 4), 'half': (2, 2), 'i32': (4, 4), 'i64': (8, 8), 'i16': (2, 2), 'i8': (1, 1), 'i1': (1, 1),
                   'double': (8, 8)}
        if t in scalars:
            return scalars[t]
        m = re.match(r'^<(\d+) x (\w+)>$', t)
        if m:
            n, (es, _) = int(m.group(1)), scalars[m.group(2)]
            size = es * (4 if n == 3 else n)
            return size, size
        m = re.match(r'^\[(\d+) x (.+)\]$', t)
        if m:
            s, a = self.layout(m.group(2))
            return int(m.group(1)) * s, a
        if t.startswith('{') or t.startswith('<{'):
            packed = t.startswith('<{')
            off, align = 0, 1
            for f in self.fields(t):
                s, a = self.layout(f)
                if not packed:
                    off = (off + a - 1) // a * a
                    align = max(align, a)
                off += s
            return (off + align - 1) // align * align, align
        raise Refuse('no layout for type ' + t)

    def fields(self, t):
        t = self.resolve(t)
        inner = t[2:-2] if t.startswith('<{') else t[1:-1]
        return split_top(inner)

    def field_offset(self, t, k):
        t = self.resolve(t)
        packed = t.startswith('<{')
        off = 0
        for i, f in enumerate(self.fields(t)):
            s, a = self.layout(f)
            if not packed:
                off = (off + a - 1) // a * a
            if i == k:
                return off, f
            off += s
        raise Refuse('field %d of %s' % (k, t))


def hlsl_type(t):
    t = t.strip()
    base = {'float': 'float', 'half': 'float', 'i32': 'int', 'i64': 'int', 'i16': 'int', 'i8': 'int', 'i1': 'bool',
            'double': 'float'}
    if t in base:
        return base[t]
    m = re.match(r'^<(\d+) x (\w+)>$', t)
    if m:
        return base[m.group(2)] + m.group(1)
    raise Refuse('no HLSL type for ' + t)


def vec_len(t):
    m = re.match(r'^<(\d+) x (\w+)>$', t.strip())
    return int(m.group(1)) if m else 1


def elem_type(t):
    m = re.match(r'^<(\d+) x (\w+)>$', t.strip())
    return m.group(2) if m else t.strip()


def fconst(s):
    s = s.strip()
    if s.startswith('0xH'):   # a half's own bits
        return repr(struct.unpack('>e', bytes.fromhex(s[3:].rjust(4, '0')))[0])
    if s.startswith('0x'):
        # LLVM writes doubles' bits for float/half constants in hex.
        v = struct.unpack('>d', bytes.fromhex(s[2:].rjust(16, '0')))[0]
        return repr(float(v))
    return repr(float(s))


# ---------------------------------------------------------------------------------------------------------- metadata
class Meta:
    def __init__(self, text):
        self.nodes = {}
        for m in re.finditer(r'^!(\d+) = (?:distinct )?!\{(.*)\}\s*$', text, re.M):
            self.nodes[int(m.group(1))] = m.group(2)
        self.named = {}
        for m in re.finditer(r'^!([A-Za-z][\w.]*) = !\{(.*)\}\s*$', text, re.M):
            self.named[m.group(1)] = [int(x.strip()[1:]) for x in m.group(2).split(',') if re.match(r'^!\d+$', x.strip())]

    def items(self, n):
        return split_top(self.nodes[n])

    def refs(self, n):
        return [int(x[1:]) for x in self.items(n) if x.startswith('!') and x[1:].isdigit()]

    def strings(self, n):
        return [x for x in self.items(n)]


def parse_arg_md(items):
    """An argument's metadata list -> dict: index, kind, location index, name, struct info id, access."""
    d = {'raw': items}
    vals = [x for x in items]
    if vals and vals[0].startswith('i32 '):
        d['index'] = int(vals[0].split()[1]); vals = vals[1:]
    d['kind'] = vals[0].strip('!"') if vals else ''
    for i, v in enumerate(vals):
        v2 = v.strip()
        if v2 == '!"air.location_index"':
            d['location'] = int(vals[i + 1].split()[1])
        if v2 == '!"air.arg_name"':
            d['name'] = vals[i + 1].strip('!"')
        if v2 == '!"air.arg_type_name"':
            d['type_name'] = vals[i + 1].strip('!"')
        if v2 == '!"air.address_space"':
            d['address_space'] = int(vals[i + 1].split()[1])
    if d['kind'] in ('air.vertex_output', 'air.fragment_input'):
        d['user'] = vals[1].strip('!"')
    return d


# ---------------------------------------------------------------------------------------------------------- translation
INTRINSIC_UNARY = {'fabs': 'abs', 'floor': 'floor', 'ceil': 'ceil', 'sqrt': 'sqrt', 'rsqrt': 'rsqrt', 'fract': 'frac',
                   'exp2': 'exp2', 'log2': 'log2', 'sin': 'sin', 'cos': 'cos', 'tan': 'tan', 'trunc': 'trunc',
                   'rint': 'round', 'round': 'round', 'saturate': 'saturate', 'exp': 'exp', 'log': 'log',
                   'length': 'length', 'normalize': 'normalize', 'sign': 'sign', 'fast_fabs': 'abs'}
INTRINSIC_BINARY = {'fmin': 'min', 'fmax': 'max', 'pow': 'pow', 'powr': 'pow', 'dot': 'dot', 'minnum': 'min', 'maxnum': 'max',
                    'step': 'step', 'atan2': 'atan2', 'distance': 'distance', 'fmod': 'fmod', 'min': 'min', 'max': 'max'}


class Translator:
    def __init__(self, text, types, meta):
        self.text, self.types, self.meta = text, types, meta
        self.lines = []
        self.vals = {}       # %name -> HLSL expression (all SSA values become locals)
        self.vtype = {}      # %name -> LLVM type
        self.ptrs = {}       # %name -> (buffer HLSL name, byte offset expression)
        self.sampler_globals = {}
        self.sampler_states = {}   # HLSL name of an inline sampler -> its state
        self.constants = {}  # @global of a function constant -> its index
        self.kinds = {}      # HLSL texture name -> 'depth2d' / 'depth2d_ms'
        self.prefix, self.depth, self.calls, self.kernel = '', 0, [0], False

    def composite(self, t):
        return self.types.resolve(t).startswith(('{', '<{', '['))

    def variable(self, name):
        return 'v_' + self.prefix + re.sub(r'\W', '_', name[1:])

    def local(self, name, llty, expr):
        v = self.variable(name)
        if self.composite(llty):
            # aggregates: one local per field
            for k, f in enumerate(self.fields(llty)):
                self.lines.append('    %s %s_%d = %s;' % (hlsl_type(f), v, k, expr[k]))
            self.vals[name] = v
        else:
            self.lines.append('    %s %s = %s;' % (hlsl_type(llty), v, expr))
            self.vals[name] = v
        self.vtype[name] = llty

    def value(self, ty, tok):
        tok = tok.strip()
        if tok.startswith('%'):
            if tok in self.ptrs:
                raise Refuse('pointer used as a value: ' + tok)
            return self.vals[tok]
        t = ty.strip()
        if tok in ('poison', 'undef', 'zeroinitializer'):
            return '(%s)0' % hlsl_type(t)
        if tok.startswith('splat ('):
            inner = tok[len('splat ('):-1].split(None, 1)
            return '(%s)(%s)' % (hlsl_type(t), self.scalar_const(inner[0], inner[1]))
        if tok.startswith('<'):
            elems = split_top(tok[1:-1])
            parts = []
            for e in elems:
                et, ev = e.split(None, 1)
                parts.append('0' if ev in ('poison', 'undef') else self.scalar_const(et, ev))
            return '%s(%s)' % (hlsl_type(t), ', '.join(parts))
        return self.scalar_const(t, tok)

    def scalar_const(self, t, v):
        v = v.strip()
        if v in ('poison', 'undef'):
            return '0'
        if t in ('float', 'half', 'double'):
            return fconst(v)
        if t == 'i1':
            return 'true' if v in ('true', '1') else 'false'
        return str(int(v))

    def lane(self, expr, ty, i):
        return expr if vec_len(ty) == 1 else '(%s).%s' % (expr, 'xyzw'[i])

    def run(self, fn_text, params):
        """The body. Blocks are written in order of the flow: after a branch both ways up to where they meet, then the rest."""
        blocks, order, cur = {}, [], None
        for line in fn_text.split('\n')[1:]:
            m = re.match(r'^("?[\w.$-]+"?):', line)
            if m or cur is None:
                cur = '%' + m.group(1) if m else '%entry'
                blocks[cur] = []; order.append(cur)
                if m: continue
            line = re.sub(r', !\S+ !\d+', '', line.strip())
            line = re.sub(r'#\d+', '', line).strip()
            if line and line != '}' and not line.startswith(';'):
                blocks[cur].append(line)
        follow, phis = {}, {}
        for b in order:
            last = blocks[b][-1]
            follow[b] = re.findall(r'label (%"?[\w.$-]+"?)', last) if last.startswith('br ') else []
            if not (last.startswith('br ') or last.startswith('ret') or last == 'unreachable'):
                raise Refuse('instruction ' + last.split()[0])
            phis[b] = [l for l in blocks[b] if re.match(r'^%[\w.]+ = phi ', l)]
        loops = {b for b in order if b in follow[b]}   # blocks that run again until they leave
        for b in loops: follow[b] = [n for n in follow[b] if n != b]
        # the entry block has no name of its own in the text: phis name it by its number
        numbers = [n for b in order for l in phis[b] for n in re.findall(r', (%[\w.]+) \]', l) if n not in blocks]
        entry = {n: order[0] for n in numbers}
        if len(set(numbers)) > 1:
            raise Refuse('unknown blocks ' + ' '.join(sorted(set(numbers))))
        after = {}   # block -> all blocks reachable from it, itself included
        def reach(b, path):
            if b in path: raise Refuse('a loop (at block %s)' % b)
            if b not in after:
                after[b] = {b}
                for n in follow[b]: after[b] = after[b] | reach(n, path | {b})
            return after[b]
        reach(order[0], frozenset())
        def meets(b):
            """The nearest block every way from b goes through (None: the ways end)."""
            def on_all(x, target):
                return x == target or (bool(follow[x]) and all(on_all(n, target) for n in follow[x]))
            both = [x for x in after[b] if x != b and all(on_all(n, x) for n in follow[b])]
            return next((x for x in both if all(y in after[x] for y in both)), None)
        incoming = {}
        for b in order:
            for l in phis[b]:
                m = re.match(r'^(%[\w.]+) = phi (?:(?:fast|nnan|ninf|nsz|arcp|contract|afn|reassoc) )*(.*)$', l)
                name, rest = m.group(1), m.group(2)
                t, rest = self.typed(rest)
                if self.composite(t): raise Refuse('phi of ' + t)
                v = self.variable(name)
                self.lines.append('    %s %s = (%s)0;' % (hlsl_type(t), v, hlsl_type(t)))
                self.vals[name], self.vtype[name] = v, t
                for e in re.findall(r'\[ (.+?), (%[\w.]+) \]', rest):
                    incoming.setdefault((entry.get(e[1], e[1]), b), []).append((v, t, e[0]))
        def edge(b, n):
            moves = [(v, t, self.value(t, x)) for v, t, x in incoming.get((b, n), [])]
            for k, (v, t, x) in enumerate(moves):   # all at once, as a phi has it
                self.lines.append('    %s %s_n = %s;' % (hlsl_type(t), v, x) if len(moves) > 1 else '    %s = %s;' % (v, x))
            if len(moves) > 1:
                for v, t, x in moves: self.lines.append('    %s = %s_n;' % (v, v))
        def write(b, stop):
            while b is not None and b != stop:
                if b in loops:
                    if len(follow[b]) != 1: raise Refuse('a loop without an end (at block %s)' % b)
                    self.lines.append('    [loop] while (true) {')
                    for l in blocks[b]:
                        if l not in phis[b] and not l.startswith('br '): self.inst(l)
                    m = re.match(r'^br i1 (\S+), label (%"?[\w.$-]+"?)', blocks[b][-1])
                    self.lines.append('    if (%s%s) {' % ('!' if m.group(2) == b else '', self.value('i1', m.group(1))))
                    edge(b, follow[b][0])
                    self.lines.append('    break; }')
                    edge(b, b)
                    self.lines.append('    }')
                    b = follow[b][0]; continue
                for l in blocks[b]:
                    if l not in phis[b] and not l.startswith('br ') and l != 'unreachable': self.inst(l)
                if not follow[b]: return
                if len(follow[b]) == 1:
                    edge(b, follow[b][0]); b = follow[b][0]; continue
                cond = re.match(r'^br i1 (\S+),', blocks[b][-1]).group(1)
                end = meets(b)
                if end is None: raise Refuse('ways that do not meet again')
                yes, no = follow[b]
                for way, text in ((yes, '    if (%s) {' % self.value('i1', cond)), (no, '    else {')):
                    self.lines.append(text)
                    edge(b, way); write(way, end)
                    self.lines.append('    }')
                b = end
        write(order[0], None)
        return self.lines

    def inline(self, dest, rt, fname, args):
        """A function of the module, written out here with names of its own."""
        fm = FnMatch(self.text, fname)
        self.calls[0] += 1
        sub = Translator(self.text, self.types, self.meta)
        sub.lines, sub.calls, sub.constants, sub.kinds, sub.sampler_globals, sub.sampler_states = self.lines, self.calls, self.constants, self.kinds, self.sampler_globals, self.sampler_states
        sub.kernel = self.kernel
        sub.prefix, sub.depth = 'f%d_' % self.calls[0], self.depth + 1
        if sub.depth > 8: raise Refuse('calls nested too deep: ' + fname)
        for p, (t, v) in zip(split_top(fm.group(2)), args):
            name = p.split()[-1]
            if v in self.ptrs: sub.ptrs[name] = self.ptrs[v]
            elif v in self.vals: sub.vals[name] = self.vals[v]; sub.vtype[name] = t
            elif v.startswith('@'): sub.vals[name] = self.sampler_globals[v]
            elif self.composite(t):   # a constant matrix: one variable per column
                sub.local(name, t, self.elements(t, v))
            else: sub.vals[name] = '(%s)' % self.value(t, v)
        sub.run(fm.group(0), None)
        t, v = sub.ret
        if dest is None: return
        if self.composite(t): self.vals[dest] = sub.vals[v]
        else: self.vals[dest] = sub.value(t, v)
        self.vtype[dest] = t

    def inst(self, line):
        m = re.match(r'^(%[\w.]+) = (.*)$', line)
        dest, rest = (m.group(1), m.group(2)) if m else (None, line)
        rest = re.sub(r'\b(fast|nnan|ninf|nsz|arcp|contract|afn|reassoc|nuw|nsw|exact|inbounds|tail|noundef|disjoint|nneg)\b ?', '', rest).strip()
        op = rest.split()[0]
        if op == 'ret':
            self.ret = self.typed(rest[3:].strip()) if rest.strip() != 'ret void' else ('void', None)
            return
        if op == 'getelementptr':
            body = rest[len('getelementptr'):].strip()
            args = split_top(body)
            src_t = args[0]
            base = args[1].split()[-1]
            buf, off = self.ptrs[base]
            cur_t = src_t
            first = True
            for a in args[2:]:
                it, iv = a.split()[0], a.split()[-1]
                if first:
                    size, _ = self.types.layout(cur_t)
                    off = self.add_off(off, iv, size)
                    first = False
                    continue
                rt = self.types.resolve(cur_t)
                if rt.startswith('{') or rt.startswith('<{'):
                    fo, ft = self.types.field_offset(rt, int(iv))
                    off = self.add_off(off, '%d' % fo, 1)
                    cur_t = ft
                elif rt.startswith('['):
                    et = re.match(r'^\[\d+ x (.+)\]$', rt).group(1)
                    off = self.add_off(off, iv, self.types.layout(et)[0])
                    cur_t = et
                elif rt.startswith('<'):
                    et = elem_type(rt)
                    off = self.add_off(off, iv, self.types.layout(et)[0])
                    cur_t = et
                else:
                    raise Refuse('getelementptr into ' + rt)
            self.ptrs[dest] = (buf, off)
            return
        if op == 'load':
            body = rest[len('load'):].strip()
            args = split_top(body)
            t = args[0]
            p = args[1].split()[-1]
            if p in self.constants:
                if t not in ('i8', 'i32', 'float'): raise Refuse('function constant of type ' + t)
                self.local(dest, t, '(%s)(MTL_FC_%d)' % (hlsl_type(t), self.constants[p]))
                return
            if p not in self.ptrs: raise Refuse('load from ' + p)
            buf, off = self.ptrs[p]
            self.local(dest, t, self.load_expr(buf, off, t))
            return
        if op in ('fadd', 'fsub', 'fmul', 'fdiv', 'frem', 'add', 'sub', 'mul', 'sdiv', 'udiv', 'and', 'or', 'xor', 'shl',
                  'lshr', 'ashr', 'srem', 'urem'):
            body = rest[len(op):].strip()
            t, a = body.split(None, 1)
            if t.startswith('<'):
                t_end = body.index('>') + 1
                t = body[:t_end]; a = body[t_end:].strip()
            x, y = split_top(a)
            sym = {'fadd': '+', 'fsub': '-', 'fmul': '*', 'fdiv': '/', 'frem': '%', 'add': '+', 'sub': '-', 'mul': '*',
                   'sdiv': '/', 'udiv': '/', 'and': '&', 'or': '|', 'xor': '^', 'shl': '<<', 'lshr': '>>', 'ashr': '>>',
                   'srem': '%', 'urem': '%'}[op]
            if op == 'frem':
                self.local(dest, t, 'fmod(%s, %s)' % (self.value(t, x), self.value(t, y)))
            else:
                self.local(dest, t, '(%s %s %s)' % (self.value(t, x), sym, self.value(t, y)))
            return
        if op in ('fneg',):
            t, a = self.typed(rest[len(op):].strip())
            self.local(dest, t, '(-%s)' % self.value(t, a))
            return
        if op in ('fptrunc', 'fpext', 'zext', 'sext', 'trunc', 'sitofp', 'uitofp', 'fptosi', 'fptoui', 'bitcast'):
            m2 = re.match(r'^%s (.+) (\S+) to (.+)$' % op, rest)
            ft, v, tt = m2.group(1), m2.group(2), m2.group(3)
            e = self.value(ft, v)
            if op == 'bitcast' and elem_type(ft) != elem_type(tt):
                fn = 'asfloat' if elem_type(tt) in ('float',) else 'asint'
                e = '%s(%s)' % (fn, e)
            elif op in ('uitofp', 'zext') and elem_type(ft) == 'i1':
                e = '(%s)(%s)' % (hlsl_type(tt), e)
            else:
                e = '(%s)(%s)' % (hlsl_type(tt), e)
            self.local(dest, tt, e)
            return
        if op in ('fcmp', 'icmp'):
            m2 = re.match(r'^\w+ (\w+) (<[^>]+>|\S+) (.+)$', rest)
            cond, t, a = m2.group(1), m2.group(2), m2.group(3)
            x, y = split_top(a)
            sym = {'oeq': '==', 'ueq': '==', 'eq': '==', 'one': '!=', 'une': '!=', 'ne': '!=', 'olt': '<', 'ult': '<',
                   'slt': '<', 'ole': '<=', 'ule': '<=', 'sle': '<=', 'ogt': '>', 'ugt': '>', 'sgt': '>', 'oge': '>=',
                   'uge': '>=', 'sge': '>='}.get(cond)
            if sym is None:
                raise Refuse('comparison ' + cond)
            bt = 'i1' if vec_len(t) == 1 else '<%d x i1>' % vec_len(t)
            self.local(dest, bt, '(%s %s %s)' % (self.value(t, x), sym, self.value(t, y)))
            return
        if op == 'select':
            args = split_top(rest[len('select'):].strip())
            ct, cv = self.typed(args[0]); t, x = self.typed(args[1]); _, y = self.typed(args[2])
            self.local(dest, t, '(%s ? %s : %s)' % (self.value(ct, cv), self.value(t, x), self.value(t, y)))
            return
        if op == 'extractelement':
            args = split_top(rest[len('extractelement'):].strip())
            t, v = self.typed(args[0]); it, iv = self.typed(args[1])
            if iv.isdigit():
                self.local(dest, elem_type(t), self.lane(self.value(t, v), t, int(iv)))
            else:
                self.local(dest, elem_type(t), '%s[%s]' % (self.value(t, v), self.value(it, iv)))
            return
        if op == 'insertelement':
            args = split_top(rest[len('insertelement'):].strip())
            t, v = self.typed(args[0]); et, ev = self.typed(args[1]); it, iv = self.typed(args[2])
            base = self.value(t, v)
            self.local(dest, t, base)
            self.lines.append('    %s[%s] = %s;' % (self.vals[dest], self.value(it, iv), self.value(et, ev)))
            return
        if op == 'shufflevector':
            args = split_top(rest[len('shufflevector'):].strip())
            t1, a = self.typed(args[0]); t2, b = self.typed(args[1]); mt, mask = self.typed(args[2])
            n1 = vec_len(t1)
            if mask.strip() == 'zeroinitializer':
                idx = [0] * vec_len(mt)
            else:
                idx = [(-1 if e.split()[1] in ('poison', 'undef') else int(e.split()[1])) for e in split_top(mask.strip()[1:-1])]
            av, bv = self.value(t1, a), self.value(t2, b)
            parts = []
            for i in idx:
                if i < 0:
                    parts.append('0')
                elif i < n1:
                    parts.append(self.lane(av, t1, i))
                else:
                    parts.append(self.lane(bv, t2, i - n1))
            rt = '<%d x %s>' % (len(idx), elem_type(t1))
            self.local(dest, rt, '%s(%s)' % (hlsl_type(rt), ', '.join(parts)) if len(idx) > 1 else parts[0])
            return
        if op == 'insertvalue':
            args = split_top(rest[len('insertvalue'):].strip())
            at, av = self.typed(args[0]); et, ev = self.typed(args[1]); k = int(args[2])
            fields = self.fields(at)
            cur = self.elements(at, av)
            cur[k] = self.value(et, ev)
            self.local(dest, at, cur)
            return
        if op == 'extractvalue':
            args = split_top(rest[len('extractvalue'):].strip())
            at, av = self.typed(args[0]); k = int(args[1])
            self.local(dest, self.fields(at)[k], '%s_%d' % (self.vals[av], k))
            return
        if op == 'call':
            self.call(dest, rest)
            return
        raise Refuse('instruction ' + op)

    def elements(self, t, v):
        """The parts of a struct or an array, as expressions."""
        fields = self.fields(t)
        if v.startswith('%'): return ['%s_%d' % (self.vals[v], i) for i in range(len(fields))]
        if v in ('poison', 'undef', 'zeroinitializer'): return ['(%s)0' % hlsl_type(f) for f in fields]
        return [self.value(*self.typed(e)) for e in split_top(v.strip()[1:-1])]

    def fields(self, t):
        t = self.types.resolve(t)
        m = re.match(r'^\[(\d+) x (.+)\]$', t)
        return [m.group(2)] * int(m.group(1)) if m else self.types.fields(t)

    def typed(self, s):
        s = s.strip()
        if s.startswith('<') or s.startswith('{') or s.startswith('['):
            depth = 0
            for i, ch in enumerate(s):
                depth += ch in '<{['
                depth -= ch in '>}]'
                if depth == 0:
                    return s[:i + 1], s[i + 1:].strip()
        m = re.match(r'^(ptr(?: addrspace\(\d+\))?) (.+)$', s)
        if m:
            return m.group(1), m.group(2)
        t, v = s.split(None, 1)
        return t, v

    def add_off(self, off, idx, scale):
        if idx.lstrip('-').isdigit():
            add = int(idx) * scale
            if isinstance(off, int):
                return off + add
            return '(%s + %d)' % (off, add) if add else off
        e = '(%s * %d)' % (self.vals[idx], scale)
        return e if off == 0 else '(%s + %s)' % (off, e)

    def load_expr(self, buf, off, t):
        o = str(off)
        n = vec_len(t)
        et = elem_type(t)
        if et == 'half':
            raise Refuse('half values in buffers are not read yet')
        if et in ('float', 'i32'):
            fn = {1: 'Load', 2: 'Load2', 3: 'Load3', 4: 'Load4'}[n]
            raw = '%s.%s(%s)' % (buf, fn, o)
            return 'asfloat(%s)' % raw if et == 'float' else 'asint(%s)' % raw
        raise Refuse('load of ' + t)

    def call(self, dest, rest):
        m2 = re.match(r'^call (?:fast )?(?:fastcc )?(.+?) @([\w.$]+)\((.*)\)\s*$', rest)
        if not m2:
            raise Refuse('call ' + rest[:80])
        rt, fname, argstr = m2.group(1).strip(), m2.group(2), m2.group(3)
        args = []
        for a in split_top(argstr):
            a = re.sub(r'(?:captures|dereferenceable|range)\([^)]*\)|\b(readonly|writeonly|noundef|nonnull|nocapture)\b|\balign \d+\b|"[^"]*"', '', a)
            a = re.sub(r'\s+', ' ', a).strip()
            t, v = self.typed(a)
            args.append((t.strip(), v.strip()))
        base = fname.split('.')
        if fname == 'air.discard_fragment':
            self.lines.append('    discard;')
            return
        if fname == 'air.get_read_sampler':
            self.vals[dest] = ''   # a read has no sampler here
            return
        m2 = re.match(r'^air\.get_(width|height)_(?:depth|texture)_2d(_ms)?$', fname)
        if m2:
            tex, v = self.vals[args[0][1]], self.variable(dest)
            self.lines.append('    uint %s_w, %s_h, %s_n;' % (v, v, v))
            self.lines.append('    %s.GetDimensions(%s%s_w, %s_h, %s_n);' % (tex, '' if m2.group(2) else '(uint)(%s), ' % self.value(*args[1]), v, v, v))
            self.local(dest, rt, '(int)%s_%s' % (v, m2.group(1)[0]))
            return
        m2 = re.match(r'^air\.read_(?:depth|texture)_2d(_ms)?\.', fname)
        if m2:
            at = next(i for i, a in enumerate(args) if vec_len(a[0]) == 2)   # (a depth texture has one number more before the place)
            tex, xy = self.vals[args[0][1]], self.value(*args[at])
            if m2.group(1): e = '%s.Load(%s, %s)' % (tex, xy, self.value(*args[at + 1]))
            else: e = '%s.Load(int3((%s) + (%s), %s))' % (tex, xy, self.value(*args[at + 1]), self.value(*args[at + 2]))
            self.local(dest, rt, [e, '(int)1'][:len(self.types.fields(rt))])
            return
        if fname.startswith('air.write_texture_2d.'):
            self.lines.append('    %s[(uint2)(%s)] = %s;' % (self.vals[args[0][1]], self.value(*args[1]), self.value(*args[2])))
            return
        if not fname.startswith(('air.', 'llvm.')):
            self.inline(dest, rt, fname, args)
            return
        if fname.startswith('air.sample_texture_2d'):
            tex = self.vals[args[0][1]] if args[0][1] in self.vals else args[0][1]
            smp = args[1][1]
            smp_h = self.sampler_globals.get(smp, self.vals.get(smp))
            coord = self.value(args[2][0], args[2][1])
            if fname.startswith('air.sample_texture_2d_array'):
                coord = 'float3(%s, %s)' % (coord, self.value(args[3][0], args[3][1]))
            expr = '%s.Sample(%s, %s)' % (tex, smp_h, coord)
            if self.kernel:   # (no neighbours to take a level from: the one said, or the first)
                flags = [i for i, a in enumerate(args) if a[0] == 'i1']
                level = self.value(*args[flags[1] + 1]) if len(flags) > 1 and args[flags[1]][1] == 'true' else '0'
                expr = '%s.SampleLevel(%s, %s, %s)' % (tex, smp_h, coord, level)
            state = self.sampler_states.get(smp_h)
            if state and state['pixelCoordinates']:   # places counted in texels
                if not self.kernel or 'array' in fname: raise Refuse('pixel coordinates outside a kernel')
                if state['mag'] == state['min'] == 0 and state['address'][:2] == [0, 0]: expr = '%s.Load(int3(floor(%s), %s))' % (tex, coord, level)   # (outside: zero)
                else: raise Refuse('pixel coordinates with a filter or an edge')
            fields = self.types.fields(rt)
            self.local(dest, rt, [expr, '(int)1'][:len(fields)] if True else expr)
            return
        if fname.startswith('air.convert.') or fname.startswith('air.fast_convert'):
            t, v = args[0]
            self.local(dest, rt, '(%s)(%s)' % (hlsl_type(rt), self.value(t, v)))
            return
        name = base[1] if base[0] in ('air', 'llvm') else None
        if name and name.startswith('fast_'):
            name = name[5:]
        if name in INTRINSIC_UNARY and len(args) == 1:
            self.local(dest, rt, '%s(%s)' % (INTRINSIC_UNARY[name], self.value(*args[0])))
            return
        if name in INTRINSIC_BINARY and len(args) == 2:
            self.local(dest, rt, '%s(%s, %s)' % (INTRINSIC_BINARY[name], self.value(*args[0]), self.value(*args[1])))
            return
        if name in ('clamp',) and len(args) == 3:
            self.local(dest, rt, 'clamp(%s, %s, %s)' % tuple(self.value(*a) for a in args))
            return
        if name in ('mix',) and len(args) == 3:
            self.local(dest, rt, 'lerp(%s, %s, %s)' % tuple(self.value(*a) for a in args))
            return
        if name in ('fma', 'fmuladd') and len(args) == 3:
            self.local(dest, rt, 'mad(%s, %s, %s)' % tuple(self.value(*a) for a in args))
            return
        raise Refuse('call of ' + fname)


def sampler_desc(words):
    w = words[0] & ~(1 << 63)
    f = lambda shift, mask: (w >> shift) & mask
    def half(v):
        return struct.unpack('<e', struct.pack('<H', v & 0xffff))[0]
    return {'address': [f(0, 7), f(3, 7), f(6, 7)], 'mag': f(9, 3), 'min': f(11, 3), 'mip': f(13, 3),
            'pixelCoordinates': f(15, 1), 'compare': f(16, 15), 'maxAnisotropy': f(20, 15) + 1,
            'lodMin': half(w >> 24), 'lodMax': half(w >> 40), 'border': f(56, 3), 'lodBias': half(words[1]) if len(words) > 1 else 0}


def translate_module(text):
    types, meta = Types(text), Meta(text)
    out = []
    for stage_key in ('air.vertex', 'air.fragment', 'air.kernel', 'air.visible'):
        for entry in meta.named.get(stage_key, []):
            items = meta.items(entry)
            if stage_key == 'air.visible':
                out.append(translate_colour_effect(text, types, meta, items))
                continue
            fname = items[0].split('@')[1]
            outs_n, args_n = int(items[1][1:]), int(items[2][1:])
            fm = FnMatch(text, fname)
            params = split_top(fm.group(2))
            args_md = [parse_arg_md(meta.items(r)) for r in meta.refs(args_n)]
            outs_md = [parse_arg_md(meta.items(r)) for r in meta.refs(outs_n)]
            tr = Translator(text, types, meta)
            # function constants: the initialiser copies the constant to the global the shader reads
            made = {m.group(1): m.group(2) for m in re.finditer(r'(%\d+) = load \w+, ptr addrspace\(2\) (@[\w.]*MTL_FC_INIT_\w+)', text)}
            for m in re.finditer(r'store \w+ (%\d+), ptr addrspace\(2\) (@[\w.]+)', text):
                if m.group(1) in made: tr.constants[m.group(2)] = int(re.search(r'MTL_FC_INIT_(\d+)', made[m.group(1)]).group(1))
            for m in re.finditer(r'(@[\w.]*MTL_FC_INIT_(\d+)_\w+) = ', text): tr.constants[m.group(1)] = int(m.group(2))
            decl, inputs, bindings = [], [], {'buffers': [], 'textures': [], 'samplers': [], 'constSamplers': []}
            # inline samplers
            for k, gm in enumerate(re.finditer(r'^(@[\w.]+) = internal addrspace\(2\) constant \[2 x i64\] \[i64 (-?\d+), i64 (-?\d+)\]',
                                               text, re.M)):
                if k > 3:
                    raise Refuse('more than 4 inline samplers')
                if gm.group(1) not in fm.group(3):
                    continue
                hname = 'mtl_csmp_%d' % k
                last = 11 if stage_key == 'air.kernel' else 15   # (a kernel's are bound like its other samplers)
                decl.append('SamplerState %s : register(s%d);' % (hname, last - k))
                tr.sampler_globals[gm.group(1)] = hname
                words = [int(gm.group(2)) & (2 ** 64 - 1), int(gm.group(3)) & (2 ** 64 - 1)]
                tr.sampler_states[hname] = sampler_desc(words)
                bindings['constSamplers'].append({'register': last - k, 'state': sampler_desc(words)})
            tr.kernel = stage_key == 'air.kernel'
            points = any(md['kind'] == 'air.point_size' for md in outs_md)   # (drawn as squares of two triangles: Direct3D's points have one pixel)
            sig, late = [], []
            for md, p in zip(args_md, params):
                pname = p.split()[-1]
                kind = md['kind']
                if kind == 'air.function_constant':   # an argument that is there only with this constant set: bound in any case
                    md = parse_arg_md([md['raw'][0]] + md['raw'][3:]); kind = md['kind']
                if kind == 'air.buffer':
                    n = md['location']
                    if n > (14 if points else 15):
                        raise Refuse('buffer index %d' % n)
                    hname = 'mtl_buf_%d' % n
                    decl.append('ByteAddressBuffer %s : register(t%d);' % (hname, 16 + n))
                    tr.ptrs[pname] = (hname, 0)
                    bindings['buffers'].append({'index': n, 'name': md.get('name', '')})
                elif kind == 'air.texture':
                    n = md['location']
                    hname = 'mtl_tex_%d' % n
                    ttype = md.get('type_name', '').split('<')[0]
                    shape = {'texture2d': 'Texture2D<float4>', 'texture2d_array': 'Texture2DArray<float4>', 'depth2d': 'Texture2D<float>', 'depth2d_ms': 'Texture2DMS<float>',
                             'texture2d_ms': 'Texture2DMS<float4>'}.get(ttype)
                    if shape is None: raise Refuse('texture type ' + ttype)
                    if '!"air.read_write"' in md['raw']: raise Refuse('a texture both read and written')
                    if '!"air.write"' in md['raw']:
                        if stage_key != 'air.kernel' or ttype != 'texture2d' or n > 7: raise Refuse('writing to ' + ttype)
                        # (what a texel is depends on the texture bound: lb_metal.m says it with the format)
                        decl.append('#ifndef LB_TEXEL_%d\n#define LB_TEXEL_%d float4\n#endif\nRWTexture2D<LB_TEXEL_%d> %s : register(u%d);' % (n, n, n, hname, n))
                        tr.vals[pname] = hname
                        bindings['textures'].append({'index': n, 'name': md.get('name', ''), 'type': md.get('type_name', ''), 'access': 'write'})
                        continue
                    decl.append('%s %s : register(t%d);' % (shape, hname, n))
                    tr.vals[pname] = hname
                    bindings['textures'].append({'index': n, 'name': md.get('name', ''), 'type': md.get('type_name', '')})
                elif kind == 'air.sampler':
                    n = md['location']
                    hname = 'mtl_smp_%d' % n
                    decl.append('SamplerState %s : register(s%d);' % (hname, n))
                    tr.vals[pname] = hname
                    bindings['samplers'].append({'index': n})
                elif kind == 'air.vertex_id':
                    sig.append('uint %s : SV_VertexID' % 'in_vid'); tr.vals[pname] = '(int)LB_VID' if points else '(int)in_vid'
                elif kind == 'air.instance_id':
                    sig.append('uint %s : SV_InstanceID' % 'in_iid'); tr.vals[pname] = '(int)in_iid'
                elif kind == 'air.position':
                    sig.append('float4 in_pos : SV_Position'); tr.vals[pname] = 'in_pos'
                elif kind == 'air.fragment_input':
                    sem = re.sub(r'\W', '_', md['user'])
                    t = p.split()[0] if not p.startswith('<') else p[:p.index('>') + 1]
                    sig.append('%s%s in_%s : %s' % ('nointerpolation ' if hlsl_type(t).startswith('int') else '', hlsl_type(t), sem, sem)); tr.vals[pname] = 'in_' + sem
                    inputs.append(md['user'])
                elif kind == 'air.front_facing':
                    sig.append('bool in_ff : SV_IsFrontFace'); tr.vals[pname] = 'in_ff'
                elif kind == 'air.point_coord':   # (last, as the vertex stage has it, and after a position)
                    late.append('float2 in_ptc : LB_POINT_COORD'); tr.vals[pname] = 'in_ptc'
                elif kind == 'air.thread_position_in_grid':
                    n = vec_len(p[:p.index('>') + 1]) if p.startswith('<') else 1
                    sig.append('uint3 in_gid : SV_DispatchThreadID'); tr.vals[pname] = '(int%s)in_gid.%s' % (n if n > 1 else '', 'xyz'[:n])
                else:
                    raise Refuse('argument kind ' + kind)
            if late and not any('SV_Position' in x for x in sig): sig.insert(0, 'float4 in_pos : SV_Position')
            sig += late
            body = tr.run(fm.group(0), params)
            rt, rv = tr.ret
            stage = stage_key[4:]
            src = ['// %s: translated from Metal AIR by LogicBridge tools/air2hlsl.py' % fname] + decl
            if stage == 'kernel':
                if rt != 'void': raise Refuse('a kernel with a result')
                src.append('#ifndef LB_GROUP\n#define LB_GROUP 8, 8, 1\n#endif\n[numthreads(LB_GROUP)]')
                src.append('void %s(%s) {' % (fname, ', '.join(sig)))
                src += body
                src.append('}')
                iface = []
            elif stage == 'vertex':
                if points: src.append('#ifdef LB_POINTS\n#define LB_VID (in_vid / 6)\nByteAddressBuffer lb_viewport : register(t31);\n#else\n#define LB_VID in_vid\n#endif')
                src.append('struct VSOut {')
                fields = types.fields(rt) if (rt.startswith('{') or rt.startswith('<{')) else [rt]
                outs = []
                for k, md in enumerate(outs_md):
                    if md['kind'] == 'air.position':
                        src.append('    %s f%d : SV_Position;' % (hlsl_type(fields[k]), k)); outs.append('position')
                    elif md['kind'] == 'air.vertex_output':
                        sem = re.sub(r'\W', '_', md['user'])
                        src.append('    %s%s f%d : %s;' % ('nointerpolation ' if hlsl_type(fields[k]).startswith('int') else '', hlsl_type(fields[k]), k, sem)); outs.append(md['user'])
                    elif md['kind'] == 'air.point_size':
                        pass
                    else:
                        raise Refuse('vertex output ' + md['kind'])
                if points: src.append('#ifdef LB_POINTS\n    float2 ptc : LB_POINT_COORD;\n#endif')
                src.append('};')
                src.append('VSOut %s(%s) {' % (fname, ', '.join(sig)))
                src += body
                src.append('    VSOut o;')
                for k in range(len(outs_md)):
                    if outs_md[k]['kind'] == 'air.point_size': continue
                    src.append('    o.f%d = %s;' % (k, ('%s_%d' % (tr.vals[rv], k)) if len(fields) > 1 else tr.value(rt, rv)))
                if points:
                    at = [md['kind'] for md in outs_md]
                    if 'air.position' not in at: raise Refuse('points without a position')
                    src += ['#ifdef LB_POINTS', '    static const float2 lb_corner[6] = {float2(0, 0), float2(1, 0), float2(0, 1), float2(0, 1), float2(1, 0), float2(1, 1)};',
                            '    o.ptc = lb_corner[in_vid % 6];',
                            '    o.f%d.xy += (o.ptc - 0.5) * float2(2, -2) * clamp(%s_%d, 0, 511) / asfloat(lb_viewport.Load2(0)) * o.f%d.w;' % (at.index('air.position'), tr.vals[rv], at.index('air.point_size'), at.index('air.position')), '#endif']
                src.append('    return o;')
                src.append('}')
                iface = outs
            else:
                if len(outs_md) != 1 or outs_md[0]['kind'] != 'air.render_target':
                    raise Refuse('fragment outputs other than one colour target')
                src.append('float4 %s(%s) : SV_Target0 {' % (fname, ', '.join(sig)))
                src += body
                src.append('    return (float4)(%s);' % tr.value(rt, rv))
                src.append('}')
                iface = inputs
            info = {'name': fname, 'stage': stage, 'hlsl': '\n'.join(src) + '\n', 'bindings': bindings, 'interface': iface}
            if points: info['pointSize'] = True
            if late: info['pointCoord'] = True
            used = sorted(set(int(n) for n in re.findall(r'\bMTL_FC_(\d+)\b', info['hlsl'])))
            if used:
                names = {int(m.group(2)): m.group(1) for m in re.finditer(r'@_Z\d+(\w+)\.MTL_FC_INIT_(\d+)_', text)}
                info['functionConstants'] = [{'index': n, 'name': names.get(n, '')} for n in used]
            out.append(info)
    return out


def translate_colour_effect(text, types, meta, items):
    """A stitchable function as SwiftUI's colorEffect calls it: half4 f(float2 position, half4 colour, arguments...). It becomes a kernel over the
    view's picture (texture 0, premultiplied) that writes the result (texture 1); buffer 0 holds the position of the first pixel, the distance
    of two pixels and then 16 bytes for each argument."""
    fname = items[0].split('@')[1]
    fm = FnMatch(text, fname)
    params = split_top(fm.group(2))
    kinds = [p[:p.index('>') + 1] if p.startswith('<') else p.split()[0] for p in params]
    if kinds[:2] != ['<2 x float>', '<4 x half>'] or fm.group(1).split('> ')[-1] != '<4 x half>': raise Refuse('a visible function that is no colour effect')
    tr = Translator(text, types, meta)
    tr.kernel = False
    decl = ['Texture2D<float4> mtl_tex_0 : register(t0);', '#ifndef LB_TEXEL_1', '#define LB_TEXEL_1 float4', '#endif', 'RWTexture2D<LB_TEXEL_1> mtl_tex_1 : register(u1);',
            'ByteAddressBuffer mtl_buf_0 : register(t16);', '#ifndef LB_GROUP', '#define LB_GROUP 8, 8, 1', '#endif', '[numthreads(LB_GROUP)]',
            'void %s(uint3 in_gid : SV_DispatchThreadID) {' % fname, '    float2 lb_position = asfloat(mtl_buf_0.Load2(0)) + float2(in_gid.xy) * asfloat(mtl_buf_0.Load2(8));',
            '    float4 lb_colour = mtl_tex_0.Load(int3(in_gid.xy, 0));']
    tr.vals[params[0].split()[-1]] = 'lb_position'; tr.vals[params[1].split()[-1]] = 'lb_colour'
    args = []
    for k, (p, t) in enumerate(zip(params[2:], kinds[2:])):
        if elem_type(t) not in ('float', 'half'): raise Refuse('a colour effect with an argument of type ' + t)
        n = vec_len(t); args.append(n)
        decl.append('    %s lb_arg_%d = asfloat(mtl_buf_0.Load%s(%d));' % (hlsl_type(t), k, n if n > 1 else '', 16 + 16 * k))
        tr.vals[p.split()[-1]] = 'lb_arg_%d' % k
    body = tr.run(fm.group(0), params)
    rt, rv = tr.ret
    src = ['// %s: translated from Metal AIR by LogicBridge tools/air2hlsl.py' % fname] + decl + body + ['    mtl_tex_1[in_gid.xy] = (float4)(%s);' % tr.value(rt, rv), '}']
    return {'name': fname, 'stage': 'kernel', 'hlsl': '\n'.join(src) + '\n', 'interface': [], 'colorEffect': args,
            'bindings': {'buffers': [{'index': 0, 'name': 'arguments'}], 'samplers': [], 'constSamplers': [],
                         'textures': [{'index': 0, 'name': 'content', 'type': 'texture2d<half, read>'}, {'index': 1, 'name': 'result', 'type': 'texture2d<half, write>', 'access': 'write'}]}}


class FnMatch:
    """The definition of a function: group(1) return type, group(2) parameter list, group(0) its whole text."""
    def __init__(self, text, fname):
        m = re.search(r'^define (.*?)@%s\(' % re.escape(fname), text, re.M)
        if not m:
            raise Refuse('no definition of ' + fname)
        start = m.end()
        depth, i = 1, start
        while depth:
            depth += text[i] == '('
            depth -= text[i] == ')'
            i += 1
        self.ret = re.sub(r'\b(noundef|local_unnamed_addr|internal|fastcc)\b', '', m.group(1)).strip()
        self.params = text[start:i - 1]
        end = text.index('\n}\n', i)
        self.whole = text[m.start():end + 2]

    def group(self, k):
        return {0: self.whole, 1: self.ret, 2: self.params, 3: self.whole}[k]


def split_metallib(data):
    """The LLVM bitcode modules of a .metallib (each in a 0x0B17C0DE wrapper)."""
    mods, i = [], 0
    while True:
        j = data.find(b'\xde\xc0\x17\x0b', i)
        if j < 0:
            break
        magic, ver, off, size, cpu = struct.unpack('<5I', data[j:j + 20])
        mods.append(data[j:j + off + size])
        i = j + off + size
    return mods


def main():
    src, out_dir = sys.argv[1], sys.argv[2]
    data = open(src, 'rb').read()
    sha = hashlib.sha1(data).hexdigest()
    lib_dir = os.path.join(out_dir, sha)
    os.makedirs(lib_dir, exist_ok=True)
    report = {'source': src, 'sha1': sha, 'functions': {}, 'refused': {}}
    for bc in split_metallib(data):
        try:
            text = str(llvm.parse_bitcode(bc))
        except Exception as e:
            report['refused']['?'] = 'bitcode: %s' % e
            continue
        try:
            for f in translate_module(text):
                open(os.path.join(lib_dir, f['name'] + '.hlsl'), 'w').write(f['hlsl'])
                json.dump({k: v for k, v in f.items() if k != 'hlsl'}, open(os.path.join(lib_dir, f['name'] + '.json'), 'w'), indent=1)
                report['functions'][f['name']] = f['stage']
        except Refuse as e:
            name = re.search(r'source_filename = "([^"]+)"', text)
            report['refused'][name.group(1) if name else '?'] = str(e)
        except Exception as e:
            name = re.search(r'source_filename = "([^"]+)"', text)
            report['refused'][name.group(1) if name else '?'] = 'internal: %r' % e
    json.dump(report, open(os.path.join(lib_dir, 'library.json'), 'w'), indent=1)
    print('%s: %d translated, %d refused -> %s' % (os.path.basename(src), len(report['functions']), len(report['refused']), lib_dir))
    for k, v in report['refused'].items():
        print('  refused %s: %s' % (k, v[:160]))


if __name__ == '__main__':
    main()
