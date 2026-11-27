#!/usr/bin/env python3
"""Generate CMakeLists.txt (builddefs-cmake remaken rules) from SolAR qmake .pro files.

The .pro (and included project .pri) are evaluated for each platform (linux, android, macx, win32)
and each configuration (debug, release); differences become CMake conditions / generator expressions.
"""
import glob
import os
import re
import shlex
import sys

PLATFORMS = ['linux', 'android', 'macx', 'win32']
CONFIGS = ['debug', 'release']
CONTEXTS = [(p, c) for p in PLATFORMS for c in CONFIGS]

PLATFORM_TRUE = {
    'linux': {'unix', 'linux', 'linux-g++', 'gcc'},
    'android': {'unix', 'linux', 'android'},
    'macx': {'unix', 'macx', 'mac', 'macos', 'osx', 'clang'},
    'win32': {'win32', 'windows', 'msvc', 'win64'},
}

IGNORED_VARS = {'QT', 'QMAKE_PROJECT_DEPTH', 'PROJECTCONFIG', 'DISTFILES', 'OTHER_FILES',
                'QMAKE_COMPILER_DEFINES', 'QMAKE_TARGET.arch', 'QMAKE_MAC_SDK', 'ANDROID_ABIS'}
HANDLED_VARS = {'TARGET', 'VERSION', 'FRAMEWORK', 'INSTALLSUBDIR', 'PROJECTDEPLOYDIR', 'DEPENDENCIESCONFIG',
                'CONFIG', 'DEFINES', 'INCLUDEPATH', 'SOURCES', 'HEADERS', 'LIBS', 'QMAKE_LFLAGS',
                'QMAKE_CXXFLAGS', 'QMAKE_CXXFLAGS_DEBUG', 'QMAKE_CXXFLAGS_RELEASE', 'QMAKE_CFLAGS',
                'INSTALLS', 'QMAKE_POST_LINK', 'DEBUG_LIB_SUFFIX'}
PLACEHOLDERS = {'TARGETDEPLOYDIR', 'PROJECTDEPLOYDIR', 'USERHOMEFOLDER', 'QMAKE_REMAKEN_RULES_ROOT', 'OUT_PWD'}


# ---------------------------------------------------------------------------------------------
# Lexing
# ---------------------------------------------------------------------------------------------
def strip_comment(line):
    out = []
    in_q = False
    i = 0
    while i < len(line):
        ch = line[i]
        if ch == '\\' and i + 1 < len(line):
            out.append(line[i:i + 2])
            i += 2
            continue
        if ch == '"':
            in_q = not in_q
        elif ch == '#' and not in_q:
            break
        out.append(ch)
        i += 1
    return ''.join(out)


def logical_lines(path):
    lines, buf = [], ''
    with open(path, errors='replace') as f:
        for raw in f:
            line = strip_comment(raw.rstrip('\n').rstrip('\r'))
            stripped = line.rstrip()
            if stripped.endswith('\\') and not stripped.endswith('\\\\'):
                buf += stripped[:-1] + ' '
                continue
            buf += line
            lines.append(buf)
            buf = ''
    if buf:
        lines.append(buf)
    return lines


def split_structure(line):
    """Split a line into segments : ('text', s), ('{',), ('}',) ignoring braces of $${VAR}."""
    segs, cur = [], []
    depth = 0  # depth of $${ ... }
    i = 0
    while i < len(line):
        if line.startswith('$${', i) or line.startswith('${', i):
            depth += 1
            n = 3 if line.startswith('$${', i) else 2
            cur.append(line[i:i + n])
            i += n
            continue
        ch = line[i]
        if ch == '}' and depth > 0:
            depth -= 1
            cur.append(ch)
        elif ch in '{}':
            segs.append(('text', ''.join(cur)))
            cur = []
            segs.append((ch,))
        else:
            cur.append(ch)
        i += 1
    segs.append(('text', ''.join(cur)))
    return segs


def tokenize_statements(path):
    """Returns a flat list of ('stmt', text) / ('open', cond) / ('close',) / ('else',)."""
    toks = []
    for line in logical_lines(path):
        segs = split_structure(line)
        for idx, seg in enumerate(segs):
            if seg[0] == '{':
                continue
            if seg[0] == '}':
                toks.append(('close',))
                continue
            text = seg[1].strip()
            nxt = segs[idx + 1][0] if idx + 1 < len(segs) else None
            if nxt == '{':
                if text == 'else' or text == '':
                    toks.append(('open', 'else' if text == 'else' else 'true'))
                else:
                    toks.append(('open', text))
            elif text:
                toks.append(('stmt', text))
    return toks


# ---------------------------------------------------------------------------------------------
# Evaluation
# ---------------------------------------------------------------------------------------------
class Evaluator:
    def __init__(self, profile, platform, config):
        self.profile = profile
        self.prodir = os.path.dirname(os.path.abspath(profile))
        self.platform = platform
        self.config = config
        self.vars = {'CONFIG': [config, 'shared'] + sorted(PLATFORM_TRUE[platform]), 'DEFINES': []}
        self.removed_libs = []
        self.template = None
        self.findrules = None
        self.unhandled = set()
        self.warnings = []
        self.cuda = False

    # ----- expansion -----
    def get(self, name):
        if name in ('PWD', 'IN_PWD'):
            return [self.pwd]
        if name == '_PRO_FILE_PWD_':
            return [self.prodir]
        if name == 'PROJECTDEPLOYDIR':
            return ['@PROJECTDEPLOYDIR@']
        if name in PLACEHOLDERS:
            return ['@%s@' % name]
        return list(self.vars.get(name, []))

    def expand_word(self, word):
        """Expand variables in a word, returns a list of words."""
        # whole word is a single list variable
        m = re.fullmatch(r'\$\$\{?([A-Za-z_][\w\.]*)\}?', word)
        if m and not word.startswith('$$(') and '(' not in word:
            return self.get(m.group(1))
        out = ''
        i = 0
        while i < len(word):
            if word.startswith('$$(', i):  # environment variable
                j = word.index(')', i)
                out += '@ENV:%s@' % word[i + 3:j]
                i = j + 1
            elif word.startswith('$(', i):  # make variable (environment)
                j = word.index(')', i)
                out += '@ENV:%s@' % word[i + 2:j]
                i = j + 1
            elif word.startswith('$${', i):
                j = word.index('}', i)
                out += ' '.join(self.get(word[i + 3:j]))
                i = j + 1
            elif word.startswith('$$[', i):
                j = word.index(']', i)
                i = j + 1
            elif word.startswith('$$', i):
                m = re.match(r'\$\$([A-Za-z_]\w*)(\()?', word[i:])
                name = m.group(1)
                if m.group(2):  # function
                    start = i + m.end()
                    depth, j = 1, start
                    while depth:
                        if word[j] == '(':
                            depth += 1
                        elif word[j] == ')':
                            depth -= 1
                        j += 1
                    args = word[start:j - 1]
                    out += self.call(name, args)
                    i = j
                else:
                    out += ' '.join(self.get(name))
                    i += m.end()
            else:
                out += word[i]
                i += 1
        return [out] if out != '' else []

    def call(self, name, args):
        if name in ('shell_quote', 'shell_path', 'system_path', 'quote', 'clean_path', 'absolute_path'):
            return ' '.join(self.expand_value(args))
        if name == 'files':
            parts = [a.strip() for a in args.split(',')]
            vals = self.expand_value(parts[0])
            kind = 'RGLOB' if len(parts) > 1 and parts[1] == 'true' else 'GLOB'
            return ' '.join('@%s:%s@' % (kind, self.abspath(v)) for v in vals)
        if name == 'escape_expand':
            return ''  # only used for make command separators in QMAKE_POST_LINK
        if name == 'join':
            self.warnings.append('$$join() not evaluated')
            return ''
        self.warnings.append('unknown function $$%s()' % name)
        return ''

    def abspath(self, p):
        if p.startswith('@') or os.path.isabs(p):
            return os.path.normpath(p) if not p.startswith('@') else p
        return os.path.normpath(os.path.join(self.prodir, p))

    @staticmethod
    def split_words(value):
        words, cur, in_q, i = [], '', False, 0
        depth = 0  # parentheses of $$function(...) calls
        while i < len(value):
            ch = value[i]
            if ch == '\\' and i + 1 < len(value):
                cur += value[i:i + 2]
                i += 2
                continue
            if ch == '"':
                in_q = not in_q
                cur += ch
            elif ch == '(' and not in_q:
                depth += 1
                cur += ch
            elif ch == ')' and not in_q and depth > 0:
                depth -= 1
                cur += ch
            elif ch.isspace() and not in_q and depth == 0:
                if cur:
                    words.append(cur)
                cur = ''
            else:
                cur += ch
            i += 1
        if cur:
            words.append(cur)
        return words

    def expand_value(self, value):
        res = []
        for w in self.split_words(value.strip()):
            for e in self.expand_word(w):
                res.extend(self.split_words(e) if ' ' in e and '"' not in e else [e])
        return res

    # ----- conditions -----
    def eval_cond(self, cond):
        cond = cond.strip()
        # OR has lower precedence than AND (':')
        parts = self.split_top(cond, '|')
        if len(parts) > 1:
            return any(self.eval_cond(p) for p in parts)
        parts = self.split_top(cond, ':')
        if len(parts) > 1:
            return all(self.eval_cond(p) for p in parts)
        if cond.startswith('!'):
            return not self.eval_cond(cond[1:])
        m = re.fullmatch(r'(\w+)\s*\((.*)\)', cond)
        if m:
            fn, args = m.group(1), [a.strip() for a in m.group(2).split(',')]
            if fn == 'CONFIG':
                if len(args) == 2 and set(args[1].split('|')) == {'debug', 'release'}:
                    return args[0] == self.config
                return args[0] in self.get('CONFIG')
            if fn == 'contains':
                vals = self.get(args[0])
                return any(re.fullmatch(args[1], v) for v in vals)
            if fn == 'exists':
                return os.path.exists(self.abspath(' '.join(self.expand_value(args[0]))))
            if fn == 'isEmpty':
                return not self.get(args[0])
            if fn == 'equals':
                return ' '.join(self.get(args[0])) == args[1]
            if fn == 'defined':
                return args[0] in self.vars
            self.warnings.append('unknown test function %s()' % fn)
            return False
        if cond == 'true':
            return True
        if cond == 'false':
            return False
        return cond in PLATFORM_TRUE[self.platform] or cond in self.get('CONFIG')

    @staticmethod
    def split_top(s, sep):
        parts, depth, cur = [], 0, ''
        for ch in s:
            if ch == '(':
                depth += 1
            elif ch == ')':
                depth -= 1
            if ch == sep and depth == 0:
                parts.append(cur)
                cur = ''
            else:
                cur += ch
        parts.append(cur)
        return parts

    # ----- statements -----
    def run_file(self, path):
        saved = getattr(self, 'pwd', None)
        self.pwd = os.path.dirname(os.path.abspath(path))
        toks = tokenize_statements(path)
        stack = []  # list of (active, last_cond_result)
        last_closed = None
        for tok in toks:
            active = all(s[0] for s in stack)
            if tok[0] == 'open':
                cond = tok[1]
                if cond == 'else' or cond.startswith('else'):
                    res = not last_closed if last_closed is not None else False
                else:
                    res = self.eval_cond(cond) if active else False
                stack.append((res, res))
                last_closed = None
                continue
            if tok[0] == 'close':
                if stack:
                    last_closed = stack.pop()[1]
                continue
            last_closed = None
            if active:
                self.statement(tok[1])
        self.pwd = saved

    def statement(self, text):
        # single line scope 'cond: statement'
        m = re.match(r'^([!\w\(\)\|,\s\.]+?)\s*:\s*(?=[A-Za-z_])(.*)$', text)
        if m and '=' not in m.group(1) and not re.match(r'^\w+\s*\(', text.strip()) or \
                (m and re.match(r'^\w+\(.*\)\s*:', text)):
            if self.eval_cond(m.group(1)):
                self.statement(m.group(2))
            return
        m = re.match(r'^([\w\.]+)\s*(\+=|-=|\*=|~=|=)\s*(.*)$', text)
        if m:
            self.assign(m.group(1), m.group(2), m.group(3))
            return
        m = re.match(r'^(\w+)\s*\((.*)\)\s*$', text)
        if m:
            fn, args = m.group(1), m.group(2)
            if fn == 'include':
                self.include(args)
            elif fn in ('message', 'warning', 'error', 'unset', 'load'):
                pass
            else:
                self.warnings.append('unhandled function call : %s' % text)
            return
        self.warnings.append('unhandled statement : %s' % text)

    def include(self, args):
        raw = args.strip()
        if 'QMAKE_REMAKEN_RULES_ROOT' in raw:
            for kind in ('templatelibconfig', 'templateappconfig', 'templatelibbundle', 'remaken_install_target'):
                if kind in raw:
                    if kind != 'remaken_install_target':
                        self.template = kind
            return
        path = ' '.join(self.expand_value(raw))
        path = path.strip('"')
        full = path if os.path.isabs(path) else os.path.normpath(os.path.join(self.pwd, path))
        if os.path.basename(full) == 'findremakenrules.pri':
            self.findrules = full
            return
        if not os.path.exists(full):
            self.warnings.append('included file not found : %s' % full)
            return
        self.run_file(full)

    def assign(self, name, op, value):
        base = name.split('.')[0]
        if name in IGNORED_VARS or base in IGNORED_VARS:
            return
        if name.startswith('CUDA') or name.startswith('cuda.') or name == 'QMAKE_EXTRA_COMPILERS':
            self.cuda = True
            if name in ('CUDA_SOURCES', 'CUDA_ARCH', 'CUDA_NVCC_FLAGS', 'cuda.commands'):
                vals = self.expand_value(value)
                if op == '=':
                    self.vars[name] = vals
                else:
                    self.vars.setdefault(name, []).extend(vals)
            return
        if name not in HANDLED_VARS and not re.match(r'^\w+\.(path|files|extra|CONFIG)$', name):
            self.unhandled.add(name)
        vals = self.expand_value(value)
        if op == '=':
            self.vars[name] = vals
        elif op == '+=':
            self.vars.setdefault(name, []).extend(vals)
        elif op == '*=':
            cur = self.vars.setdefault(name, [])
            cur.extend(v for v in vals if v not in cur)
        elif op == '-=':
            cur = self.vars.setdefault(name, [])
            for v in vals:
                if v in cur:
                    cur.remove(v)
                elif name == 'LIBS':
                    self.removed_libs.append(v)
        else:
            self.warnings.append('unsupported operator %s on %s' % (op, name))


# ---------------------------------------------------------------------------------------------
# Value cleanup
# ---------------------------------------------------------------------------------------------
def unescape(v):
    """qmake value -> shell word as written in the Makefile -> final argument."""
    v = re.sub(r'\\(["\\])', r'\1', v)
    try:
        parts = shlex.split(v)
    except ValueError:
        return v
    return ' '.join(parts)


def glob_kind(p):
    """'GLOB' / 'GLOB_RECURSE' for $$files() results, None otherwise."""
    if p.startswith('@GLOB:'):
        return 'GLOB'
    if p.startswith('@RGLOB:'):
        return 'GLOB_RECURSE'
    return None


def cmake_path(p, prodir):
    if glob_kind(p):
        p = p[p.index(':') + 1:-1]
    for ph in PLACEHOLDERS:
        p = p.replace('@%s@' % ph, '${%s}' % ph)
    p = re.sub(r'@ENV:CUDA_PATH@', '${CUDA_PATH}', p)
    p = re.sub(r'@ENV:(\w+)@', r'$ENV{\1}', p)
    if os.path.isabs(p):
        rel = os.path.relpath(p, prodir)
        p = rel if not rel.startswith('../../../') else p
    p = p.replace('\\', '/')
    if p.endswith('/') and len(p) > 1:
        p = p[:-1]
    return p or '.'


def quote(s):
    if s == '' or re.search(r'[\s;"()#]', s) or '\\' in s:
        return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
    return s


# ---------------------------------------------------------------------------------------------
# Project analysis
# ---------------------------------------------------------------------------------------------
def classify(ev):
    """Returns a dict category -> list of items (ordered) for one context."""
    v = ev.vars
    prodir = ev.prodir
    win = ev.platform == 'win32'
    items = {'defs': [], 'incs': [], 'copts': [], 'cflags': [], 'libs': [], 'linkdirs': [], 'lopts': [],
             'sources': [], 'headers': []}

    def add(cat, val):
        if val not in items[cat]:
            items[cat].append(val)

    for d in v.get('DEFINES', []):
        add('defs', unescape(d))
    add('incs', '.')  # qmake always adds the project folder first (-I$$_PRO_FILE_PWD_)
    for i in v.get('INCLUDEPATH', []):
        if 'WINDOWSSDKDIR' in i:
            continue
        add('incs', cmake_path(ev.abspath(unescape(i)), prodir))
    cxx = v.get('QMAKE_CXXFLAGS', []) + v.get('QMAKE_CXXFLAGS_DEBUG' if ev.config == 'debug' else 'QMAKE_CXXFLAGS_RELEASE', [])
    skip_next = False
    for idx, f in enumerate(cxx):
        if skip_next:
            skip_next = False
            continue
        f = unescape(f)
        if f in ('-x',) and idx + 1 < len(cxx):
            add('copts', 'SHELL:-x %s' % cxx[idx + 1])
            skip_next = True
            continue
        if re.fullmatch(r'[/\\-]O[d0-3s]', f) or f == '-fPIC' or f.startswith('-std='):
            continue  # handled by CMake (build type, position independent code, CXX_STANDARD)
        if f.startswith('-D'):
            add('defs', f[2:])
            continue
        add('copts', f)
    for f in v.get('QMAKE_CFLAGS', []):
        f = unescape(f)
        if f.startswith('-std=') or f == '-fPIC':
            continue
        add('cflags', f)
    libs = v.get('LIBS', [])
    for l in libs:
        l = unescape(l)
        if 'WINDOWSSDKDIR' in l:
            continue
        if l.startswith('-L'):
            add('linkdirs', cmake_path(ev.abspath(l[2:]), prodir))
        elif l.startswith('-l'):
            add('libs', ('lib', l[2:]))
        else:
            add('libs', ('raw', l))
    lf = [unescape(x) for x in v.get('QMAKE_LFLAGS', [])]
    i = 0
    while i < len(lf):
        f = lf[i]
        if f == '-Wl,--whole-archive':
            j = lf.index('-Wl,--no-whole-archive', i)
            if not win:
                # QMAKE_LFLAGS are placed before the objects and the libraries by qmake : kept as one
                # link option (SHELL: prevents CMake from de-duplicating the group items)
                add('lopts', ('group', tuple(lf[i:j + 1])))
            i = j + 1
            continue
        if f.startswith('-l'):
            add('libs', ('lib', f[2:]))
        elif f.upper().startswith('/MACHINE') or (win and f.startswith('-Wl,')):
            pass
        else:
            add('lopts', f)
        i += 1
    for cat, var in (('sources', 'SOURCES'), ('headers', 'HEADERS')):
        for s in v.get(var, []):
            kind = glob_kind(s)
            path = cmake_path(s if kind else ev.abspath(unescape(s)), prodir)
            if not kind and '$' not in path and not os.path.exists(os.path.join(prodir, path)):
                # qmake ignores missing files at generation time, CMake fails : skipped
                ev.warnings.append('missing %s file skipped : %s' % (var, path))
                continue
            # $$files() : kept as a CMake file(GLOB) so that new files are taken into account
            add(cat, '<%s>%s' % (kind, path) if kind else path)
    return items


def installs(ev):
    res = []
    for name in ev.vars.get('INSTALLS', []):
        path = ev.vars.get(name + '.path', [])
        files = ev.vars.get(name + '.files', [])
        extra = ev.vars.get(name + '.extra', [])
        res.append((name, tuple(path), tuple(files), tuple(extra)))
    return res


def platform_expr(pset):
    pset = frozenset(pset)
    table = {
        frozenset(PLATFORMS): None,
        frozenset({'linux', 'android', 'macx'}): 'UNIX',
        frozenset({'win32'}): 'WIN32',
        frozenset({'macx'}): 'APPLE',
        frozenset({'android'}): 'ANDROID',
        frozenset({'linux'}): 'CMAKE_SYSTEM_NAME STREQUAL "Linux"',
        frozenset({'linux', 'android'}): 'CMAKE_SYSTEM_NAME MATCHES "^(Linux|Android)$"',
        frozenset({'linux', 'macx'}): 'UNIX AND NOT ANDROID',
        frozenset({'linux', 'android', 'win32'}): 'NOT APPLE',
        frozenset({'linux', 'macx', 'win32'}): 'NOT ANDROID',
        frozenset({'android', 'macx', 'win32'}): 'NOT CMAKE_SYSTEM_NAME STREQUAL "Linux"',
    }
    if pset in table:
        return table[pset]
    return ' OR '.join('(%s)' % platform_expr({p}) for p in PLATFORMS if p in pset)


def config_wrap(val, cset):
    if set(cset) == set(CONFIGS):
        return val
    if set(cset) == {'debug'}:
        return '$<$<CONFIG:Debug>:%s>' % val
    return '$<$<NOT:$<CONFIG:Debug>>:%s>' % val


def group_items(per_ctx, cat):
    """per_ctx : {(p,c): items}. Returns ordered list of (platform_expr, [(item, cset)])."""
    order = []
    for ctx in CONTEXTS:
        for it in per_ctx[ctx][cat]:
            if it not in order:
                order.append(it)
    groups = {}
    gorder = []
    for it in order:
        present = {ctx for ctx in CONTEXTS if it in per_ctx[ctx][cat]}
        # by platform : config set
        byp = {}
        for p in PLATFORMS:
            cs = frozenset(c for c in CONFIGS if (p, c) in present)
            if cs:
                byp.setdefault(cs, set()).add(p)
        for cs, ps in byp.items():
            key = platform_expr(ps)
            if key not in groups:
                groups[key] = []
                gorder.append(key)
            groups[key].append((it, cs))
    # unconditional first
    gorder.sort(key=lambda k: (k is not None,))
    return [(k, groups[k]) for k in gorder]


def fmt_lib(it):
    kind, val = it
    if kind == 'lib':
        return [val]
    if kind == 'group':
        return list(val)
    return [val]


def fmt_lopt(it):
    if isinstance(it, tuple) and it[0] == 'group':
        return ['SHELL:' + ' '.join(it[1])]
    return [it]


def generate(profile):
    prodir = os.path.dirname(os.path.abspath(profile))
    evs = {}
    for p, c in CONTEXTS:
        ev = Evaluator(profile, p, c)
        ev.run_file(profile)
        evs[(p, c)] = ev
    ref = evs[('linux', 'release')]
    target = ' '.join(ref.vars.get('TARGET', [os.path.splitext(os.path.basename(profile))[0]]))
    version = ' '.join(ref.vars.get('VERSION', ['1.0.0']))
    framework = ' '.join(ref.vars.get('FRAMEWORK', []))
    installsubdir = ' '.join(ref.vars.get('INSTALLSUBDIR', []))
    depcfg = ref.vars.get('DEPENDENCIESCONFIG', [])
    pdd = ref.vars.get('PROJECTDEPLOYDIR', [])
    config = ref.vars.get('CONFIG', [])
    is_lib = ref.template in ('templatelibconfig', 'templatelibbundle')
    libtype = 'STATIC' if ('staticlib' in config or 'static' in config) and 'shared' not in [
        x for x in config if x == 'shared'] else 'SHARED'
    if is_lib and ('staticlib' in config):
        libtype = 'STATIC'
    if ref.template == 'templatelibbundle':
        libtype = 'MODULE'
    std = '17'
    for c, s in (('c++2a', '20'), ('c++20', '20'), ('c++1z', '17'), ('c++17', '17'), ('c++14', '14'), ('c++11', '11')):
        if c in config:
            std = s
            break
    post_link = ' '.join(ref.vars.get('QMAKE_POST_LINK', []))
    install_after_build = 'install' in post_link
    removed = []
    for ev in evs.values():
        for r in ev.removed_libs:
            r = unescape(r)
            if r not in removed:
                removed.append(r)

    per_ctx = {ctx: classify(evs[ctx]) for ctx in CONTEXTS}
    warnings = sorted({w for ev in evs.values() for w in ev.warnings})
    unhandled = sorted({u for ev in evs.values() for u in ev.unhandled})
    cuda = any(ev.cuda for ev in evs.values())
    cuda_sources = [cmake_path(ref.abspath(s), prodir) for s in ref.vars.get('CUDA_SOURCES', [])]

    uses_cuda_path = 'CUDA_PATH' in repr(per_ctx)

    L = []
    w = L.append
    w('# CMake build of %s (generated from %s, using the builddefs-cmake remaken rules)' % (target, os.path.basename(profile)))
    w('cmake_minimum_required(VERSION 3.16)')
    w('')
    w('## global definitions : target name, version')
    langs = 'CXX' + (' CUDA' if cuda_sources else '')
    w('project(%s VERSION %s LANGUAGES %s)' % (target, version, langs))
    w('')
    findrules = ref.findrules
    if findrules:
        rel = os.path.relpath(os.path.splitext(findrules)[0] + '.cmake', prodir)
    else:
        rel = 'findremakenrules.cmake'
    w('include(%s)' % ('${CMAKE_CURRENT_SOURCE_DIR}/' + rel.replace('\\', '/')))
    w('include(RemakenRules)')
    w('')
    w('set(CMAKE_CXX_STANDARD %s)' % std)
    w('set(CMAKE_CXX_STANDARD_REQUIRED ON)')
    if cuda_sources:
        w('set(CMAKE_CUDA_STANDARD %s)' % std)
        w('set(CMAKE_CUDA_STANDARD_REQUIRED ON)')
    if uses_cuda_path:
        w('')
        w('## CUDA toolkit location ($(CUDA_PATH) in the qmake project)')
        w('if(NOT DEFINED CUDA_PATH)')
        w('    if(DEFINED ENV{CUDA_PATH})')
        w('        file(TO_CMAKE_PATH "$ENV{CUDA_PATH}" CUDA_PATH)')
        w('    else()')
        w('        set(CUDA_PATH "/usr/local/cuda")')
        w('    endif()')
        w('endif()')
    w('')

    def emit_list(varname, cat, comment):
        groups = group_items(per_ctx, cat)
        if not groups:
            return False
        w('## %s' % comment)
        nglob = [0]

        def item(it, ind):
            m = re.match(r'^<(GLOB|GLOB_RECURSE)>(.*)$', it)
            if not m:
                return quote(it)
            # qmake $$files() : file(GLOB) evaluated at configure time
            nglob[0] += 1
            gvar = '_%s_glob%d' % (varname.lower(), nglob[0])
            w('%sfile(%s %s CONFIGURE_DEPENDS %s)' % (ind, m.group(1), gvar, quote(m.group(2))))
            return '${%s}' % gvar

        uncond = [item(it, '') for key, its in groups if key is None for it, cs in its]
        w('set(%s' % varname)
        for x in uncond:
            w('    %s' % x)
        w(')')
        for key, its in groups:
            if key is not None:
                w('if(%s)' % key)
                vals = [item(it, '    ') for it, cs in its]
                w('    list(APPEND %s' % varname)
                for x in vals:
                    w('        %s' % x)
                w('    )')
                w('endif()')
        w('')
        return True

    has_src = emit_list('SOURCES', 'sources', 'sources')
    has_hdr = emit_list('HEADERS', 'headers', 'headers (for IDEs)')
    srcs = ('${SOURCES}' if has_src else '') + (' ${HEADERS}' if has_hdr else '')
    if cuda_sources:
        w('## CUDA sources')
        w('set(CUDA_SOURCES')
        for s in cuda_sources:
            w('    %s' % quote(s))
        w(')')
        w('')
        srcs += ' ${CUDA_SOURCES}'
    if is_lib:
        w('add_library(%s %s %s)' % (target, libtype, srcs.strip()))
    else:
        w('add_executable(%s %s)' % (target, srcs.strip()))
    w('')

    def emit_target_cmd(cmd, cat, conv=lambda x: [x], prefix_kw='PRIVATE'):
        groups = group_items(per_ctx, cat)
        out = False
        for key, its in groups:
            vals = []
            for it, cs in its:
                for x in conv(it):
                    vals.append(config_wrap(x, cs))
            if not vals:
                continue
            ind = ''
            if key is not None:
                w('if(%s)' % key)
                ind = '    '
            w('%s%s(%s %s' % (ind, cmd, target, prefix_kw))
            for x in vals:
                w('%s    %s' % (ind, quote(x)))
            w('%s)' % ind)
            if key is not None:
                w('endif()')
            out = True
        return out

    w('## INCLUDEPATH')
    emit_target_cmd('target_include_directories', 'incs')
    w('')
    w('## DEFINES')
    emit_target_cmd('target_compile_definitions', 'defs')
    w('')
    if any(per_ctx[c]['copts'] for c in CONTEXTS) or any(per_ctx[c]['cflags'] for c in CONTEXTS):
        w('## QMAKE_CXXFLAGS / QMAKE_CFLAGS')
        emit_target_cmd('target_compile_options', 'copts', conv=lambda x: ['$<$<COMPILE_LANGUAGE:CXX>:%s>' % x])
        emit_target_cmd('target_compile_options', 'cflags', conv=lambda x: ['$<$<COMPILE_LANGUAGE:C>:%s>' % x])
        w('')
    if any(per_ctx[c]['linkdirs'] or per_ctx[c]['libs'] or per_ctx[c]['lopts'] for c in CONTEXTS):
        w('## LIBS / QMAKE_LFLAGS')
        emit_target_cmd('target_link_directories', 'linkdirs')
        emit_target_cmd('target_link_libraries', 'libs', conv=fmt_lib)
        emit_target_cmd('target_link_options', 'lopts', conv=fmt_lopt)
        w('')

    w('## remaken rules : dependencies (packagedependencies*.txt), package installation')
    args = ['remaken_target(%s' % target]
    if framework:
        args.append('FRAMEWORK %s' % framework)
    if installsubdir:
        args.append('INSTALLSUBDIR %s' % installsubdir)
    if pdd:
        args.append('PROJECTDEPLOYDIR %s' % quote(cmake_path(ref.abspath(pdd[0]), prodir)))
    # externaldeps and libgroup can also be set in CONFIG or REMAKENCONFIG
    remakencfg = ref.vars.get('REMAKENCONFIG', [])
    extra = [f for f in ('externaldeps', 'libgroup') if (f in config or f in remakencfg) and f not in depcfg]
    if extra and not depcfg:
        # keep the qmake default dependencies mode (DEPENDENCIESCONFIG not defined)
        depcfg = ['sharedlib'] if not is_lib else ['static' if libtype == 'STATIC' else 'shared']
    if depcfg:
        args.append('DEPENDENCIESCONFIG %s' % ' '.join(depcfg + extra))
    if removed:
        args.append('REMOVE_LIBS %s' % ' '.join(removed))
    if install_after_build:
        # "make install" / "make install install_deps"
        args.append('INSTALL_DEPS_AFTER_BUILD' if 'install_deps' in post_link else 'INSTALL_AFTER_BUILD')
    w('\n    '.join(args) + ')')
    w('')

    if cuda_sources:
        # QMAKE_EXTRA_COMPILERS cuda (nvcc on CUDA_SOURCES) -> CMake CUDA language
        archs = []
        for ev in evs.values():
            for a in re.findall(r'sm_(\d+)', ' '.join(ev.vars.get('CUDA_ARCH', []))):
                if a not in archs:
                    archs.append(a)
        nvcc = []
        cuda_incs = []
        skip = False
        for ev in (evs[('linux', 'release')],):
            toks = ev.vars.get('CUDA_NVCC_FLAGS', [])
            for t in toks:
                if skip:
                    skip = False
                    continue
                if t in ('-gencode', '--compiler-options', '-Xcompiler'):
                    skip = True
                    continue
                if t.startswith(('arch=', '-arch', '-std=', '-O', '-G', '-g')) or t in nvcc:
                    continue
                nvcc.append(t)
            for t in ev.vars.get('cuda.commands', []):
                if t.startswith('-I') and 'XPCF_MODULE_ROOT' not in t:
                    inc = cmake_path(ev.abspath(t[2:]), prodir)
                    if inc not in [x for x in per_ctx[('linux', 'release')]['incs']] and inc not in cuda_incs:
                        cuda_incs.append(inc)
        w('## CUDA (qmake QMAKE_EXTRA_COMPILERS cuda : nvcc on CUDA_SOURCES)')
        w('## -O3 (release) and -G -g (debug) are set by CMake and remaken_cuda()')
        w('remaken_cuda(%s ARCHITECTURES %s)' % (target, ' '.join(archs)))
        if nvcc:
            w('target_compile_options(%s PRIVATE' % target)
            for t in nvcc:
                w('    $<$<COMPILE_LANGUAGE:CUDA>:%s>' % t)
            w(')')
        if cuda_incs:
            w('target_include_directories(%s PRIVATE' % target)
            for t in cuda_incs:
                w('    $<$<COMPILE_LANGUAGE:CUDA>:%s>' % t)
            w(')')
        w('')

    # QMAKE_POST_LINK commands other than 'make install [install_deps]' (handled by remaken_target)
    post_cmds = {}
    pc_order = []
    for (p, c), ev in evs.items():
        for e in ev.vars.get('QMAKE_POST_LINK', []):
            e = e.strip().strip('"').strip()
            if not e or re.match(r'^(\$\(MAKE\)|@ENV:MAKE@|make)\s+install(_deps)?\b', e):
                continue
            if e not in post_cmds:
                post_cmds[e] = set()
                pc_order.append(e)
            post_cmds[e].add(p)
    if pc_order:
        w('## qmake QMAKE_POST_LINK commands (run after the installation)')
    for e in pc_order:
        key = platform_expr(post_cmds[e])
        ind = '    ' if key else ''
        if key:
            w('if(%s)' % key)
        w('%s# %s' % (ind, e.replace(prodir, '${PWD}')))
        parts = [x.strip() for x in e.split(';') if x.strip()]
        wdir = None
        if parts and parts[0].startswith('cd '):
            wdir = cmake_path(parts[0][3:].strip(), prodir)
            parts = parts[1:]
        if parts and parts[-1] == 'cd -':
            parts = parts[:-1]
        w('%sadd_custom_command(TARGET %s POST_BUILD' % (ind, target))
        for cmd in parts:
            w('%s    COMMAND %s' % (ind, cmd))
        w('%s    WORKING_DIRECTORY %s' % (ind, quote('${CMAKE_CURRENT_SOURCE_DIR}' + ('' if wdir in (None, '.') else '/' + wdir))))
        w('%s    VERBATIM)' % ind)
        if key:
            w('endif()')
    if pc_order:
        w('')

    # INSTALLS
    inst = {}
    iorder = []
    for ctx in CONTEXTS:
        for e in installs(evs[ctx]):
            if e not in inst:
                inst[e] = set()
                iorder.append(e)
            inst[e].add(ctx)
    missing = []
    if iorder:
        w('## INSTALLS')
    glob_idx = 0
    for e in iorder:
        name, path, files, extra = e
        ctxs = inst[e]
        byp = {}
        for p in PLATFORMS:
            cs = frozenset(c for c in CONFIGS if (p, c) in ctxs)
            if cs:
                byp.setdefault(cs, set()).add(p)
        for cs, ps in byp.items():
            key = platform_expr(ps)
            ind = '    ' if key else ''
            if key:
                w('if(%s)' % key)
            dest = quote(cmake_path(' '.join(path), prodir)) if path else '${TARGETDEPLOYDIR}'
            cfgs = ''
            if set(cs) == {'debug'}:
                cfgs = ' CONFIGURATIONS Debug'
            elif set(cs) == {'release'}:
                cfgs = ' CONFIGURATIONS Release RelWithDebInfo MinSizeRel'
            ex = ' '.join(extra)
            m = re.match(r'^cp\s+(\S+)\s+(\S+)$', ex)
            if m:
                src = cmake_path(evs[('linux', 'release')].abspath(m.group(1)) if not m.group(1).startswith('@') else m.group(1), prodir)
                src = src[6:-1] if src.startswith('@GLOB:') else src
                srcabs = os.path.normpath(os.path.join(prodir, src))
                w('%s# qmake %s.extra : cp %s %s' % (ind, name, src, cmake_path(re.sub(r'@GLOB:(.*?)@', r'\1', m.group(2)), prodir)))
                w('%sinstall(PROGRAMS %s DESTINATION %s RENAME %s%s)' % (
                    ind, quote(src), dest, os.path.basename(m.group(2)), cfgs))
                if not os.path.exists(srcabs):
                    missing.append(src)
            else:
                if ex:
                    warnings.append('%s.extra not converted : %s' % (name, ex))
                # qmake expands the wildcards of INSTALLS .files : install(FILES) does not, so
                # they are converted to file(GLOB) like $$files()
                wild = [f for f in files if not glob_kind(f) and re.search(r'[*?\[]', f)]
                plain = [f for f in files if not glob_kind(f) and f not in wild]
                flist = []
                for kind in ('GLOB', 'GLOB_RECURSE'):
                    globs = [f for f in files if glob_kind(f) == kind]
                    if kind == 'GLOB':
                        globs += [cmake_path(unescape(f), prodir) for f in wild]
                    if globs:
                        var = '_%s_files%s' % (name, '_recurse' if kind == 'GLOB_RECURSE' else '')
                        pats = ' '.join(quote(cmake_path(g, prodir)) for g in globs)
                        w('%sfile(%s %s CONFIGURE_DEPENDS %s)' % (ind, kind, var, pats))
                        flist.append('${%s}' % var)
                opt = ''
                for f in plain:
                    fp = cmake_path(unescape(f), prodir)
                    flist.append(quote(fp))
                    if not os.path.exists(os.path.join(prodir, fp)) and '$' not in fp:
                        missing.append(fp)
                        opt = ' OPTIONAL'
                if flist:
                    w('%sinstall(FILES %s DESTINATION %s%s%s)' % (ind, ' '.join(flist), dest, cfgs, opt))
            if key:
                w('endif()')
    while L and L[-1] == '':
        L.pop()
    text = '\n'.join(L) + '\n'

    report = {'target': target, 'kind': 'lib' if is_lib else 'app', 'warnings': warnings,
              'unhandled': unhandled, 'cuda': cuda, 'missing': missing, 'findrules': findrules}
    return text, report


def main():
    root = sys.argv[1]
    write = '--write' in sys.argv
    if root.endswith('.pro'):  # a single project
        pros = [root]
        root = os.path.dirname(os.path.abspath(root))
    else:
        pros = sorted(p for p in glob.glob(os.path.join(root, '**', '*.pro'), recursive=True) if '/build/' not in p)
    for pro in pros:
        text, rep = generate(pro)
        out = os.path.join(os.path.dirname(pro), 'CMakeLists.txt')
        rel = os.path.relpath(pro, root)
        notes = []
        if rep['warnings']:
            notes.append('warnings=%s' % rep['warnings'])
        if rep['unhandled']:
            notes.append('unhandled=%s' % rep['unhandled'])
        if rep['cuda']:
            notes.append('CUDA')
        if rep['missing']:
            notes.append('missing=%s' % rep['missing'])
        print('%-95s %s %s' % (rel, rep['kind'], ' '.join(notes)))
        if write:
            with open(out, 'w') as f:
                f.write(text)
            if rep['findrules']:
                dst = os.path.splitext(rep['findrules'])[0] + '.cmake'
                src = os.path.expanduser('~/.remaken/rules/builddefs-cmake/findremakenrules.cmake')
                with open(src) as fi, open(dst, 'w') as fo:
                    fo.write(fi.read())
        elif '--show' in sys.argv and rel in sys.argv:
            print(text)


if __name__ == '__main__':
    main()
