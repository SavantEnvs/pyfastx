# Python-level drivers the C harness (fuzz_pyfastx.c) calls once per input.
# Each takes (path, opts): path = the fuzz bytes written to a fresh temp dir, opts = first input byte.
# Only Python exceptions are swallowed (bad input is rejected by the library with an exception);
# memory errors / UB in the C extension abort the process, which is what we are looking for.
import pyfastx


def _try(fn, *a, **k):
    try:
        return fn(*a, **k)
    except Exception:
        return None


def _walk_fastq(path, opts):
    full = bool(opts & 1)
    fq = pyfastx.Fastq(path, build_index=True, full_index=full, full_name=bool(opts & 2))
    n = len(fq)
    for attr in ("size", "is_gzip", "gc_content", "gc_skew", "avglen", "maxlen", "minlen",
                 "composition", "phred", "encoding_type"):
        _try(getattr, fq, attr)
    for r in fq:
        _try(lambda: (r.id, r.name, r.description, r.seq, r.qual, r.raw, r.quali, r.gc_content,
                      r.gc_skew, r.length if hasattr(r, "length") else len(r)))
    for i in (0, 1, n // 2, n - 1, -1):
        _try(lambda i=i: (fq[i].seq, fq[i].qual, fq[i].raw))
    keys = _try(lambda: fq.keys)
    if keys is not None:
        _try(len, keys)
        for k in _try(list, keys) or []:
            _try(lambda k=k: (k in fq, fq[k].seq, fq[k].qual, fq[k].raw))
        _try(keys.sort, "name")
        _try(list, keys)
    _try(lambda: pyfastx.Fastq(path, build_index=False)[0].seq)
    _try(lambda: pyfastx.Fastq(path, build_index=True, phred=33 if opts & 4 else 64).phred)


def fastq(path, opts):
    _try(_walk_fastq, path, opts)


def _walk_fasta(path, opts):
    fa = pyfastx.Fasta(path, uppercase=bool(opts & 1), full_index=bool(opts & 2),
                       build_index=True, full_name=bool(opts & 4), memory_index=bool(opts & 8))
    n = len(fa)
    for attr in ("size", "is_gzip", "gc_content", "gc_skew", "composition", "type", "count",
                 "longest", "shortest", "mean", "median"):
        _try(getattr, fa, attr)
    for a in ("nl", "count"):
        _try(lambda a=a: getattr(fa, a)(10) if a == "nl" else None)
    _try(fa.nl, 20)
    for s in fa:
        _try(lambda: (s.name, s.description, s.raw, s.seq, s.gc_content, s.gc_skew, s.composition,
                      s.reverse, s.complement, s.antisense, s.start if hasattr(s, "start") else 0))
        L = len(s)
        _try(lambda: s[0:L // 2])
        _try(lambda: s[-3:])
        _try(lambda: s[L // 3:L // 2:2])
        _try(lambda: s[-1:-L:-1])
        _try(lambda: s.search("ACGT"))
        _try(lambda: s.search("ACGT", "-"))
        _try(lambda: s.search("N"))
        _try(lambda: str(s[L // 2]))
    keys = _try(lambda: fa.keys)
    if keys is not None:
        for k in _try(list, keys) or []:
            _try(lambda k=k: (k in fa, fa[k].seq, fa.fetch(k, (1, 5)), fa.fetch(k, [(1, 3), (4, 9)], "-"),
                              fa.get_seq(k, 1, 8), fa.flank_seq(k, 2, 5, 3) if hasattr(fa, "flank_seq") else 0))
        _try(keys.sort, "length", reverse=True)
        _try(keys.sort, "name")
        _try(list, keys)
        _try(keys.filter, keys > 5)
        _try(keys.reset)
    for i in (0, 1, n // 2, n - 1, -1):
        _try(lambda i=i: fa[i].seq)


def fasta(path, opts):
    _try(_walk_fasta, path, opts)


def gz(path, opts):
    # the same bytes as a .gz file: exercises zran random access + inflate
    def go_fa():
        fa = pyfastx.Fasta(path, build_index=True, full_index=bool(opts & 1))
        _try(len, fa)
        for s in fa:
            _try(lambda: (s.raw, s.seq, s[1:7], s[-4:], s.search("AC")))
        for i in (0, -1, 1):
            _try(lambda i=i: fa[i][2:9])
        _try(lambda: fa.fetch(fa[0].name, (2, 11)))
    def go_fq():
        fq = pyfastx.Fastq(path, build_index=True, full_index=bool(opts & 1))
        _try(len, fq)
        for r in fq:
            _try(lambda: (r.raw, r.seq, r.qual))
        for i in (0, -1, 1):
            _try(lambda i=i: fq[i].seq)
    if opts & 2:
        _try(go_fq)
    else:
        _try(go_fa)
    _try(lambda: [x for x in pyfastx.Fastx(path)])


def fastx(path, opts):
    for kw in ({}, {"uppercase": True}, {"comment": True}, {"format": "fasta"}, {"format": "fastq"}):
        if opts & 1:
            kw = dict(kw, uppercase=True)
        def go(kw=kw):
            for rec in pyfastx.Fastx(path, **kw):
                _ = [str(x) for x in rec]
        _try(go)


def index_open(path, opts):
    # `path` is the valid sequence file; `path + ".fxi"` is the fuzzed index (written by the harness)
    if opts & 1:
        def go():
            fq = pyfastx.Fastq(path)
            for r in fq:
                _try(lambda: (r.seq, r.qual, r.raw))
            _try(lambda: fq[0].seq)
            _try(lambda: fq[-1].raw)
            _try(lambda: fq.keys and list(fq.keys))
            _try(lambda: (fq.gc_content, fq.composition, fq.avglen))
    else:
        def go():
            fa = pyfastx.Fasta(path)
            for s in fa:
                _try(lambda: (s.seq, s.raw, s[2:9], s.gc_content, s.composition))
            _try(lambda: fa[0].seq)
            _try(lambda: fa[-1].raw)
            _try(lambda: list(fa.keys))
            _try(lambda: (fa.gc_content, fa.composition, fa.longest, fa.nl(5)))
    _try(go)
