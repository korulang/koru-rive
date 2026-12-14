#!/usr/bin/env python3
"""Tier-1 command-stream comparator: golden (recording Renderer text) vs
corpusdump ops (OpRec lines). Stream-equal = same event sequence per frame:
transforms, drawPath records (style/color/thick + V-coord stream), clips.
Usage: tier1_compare.py <fixture> [<fixture>...]  (run from koru-rive root)
"""
import re, os, sys

def parse_ops(path, *, strict=False):
    boards, frames = {}, {}
    cur = None
    with open(path, errors="strict" if strict else "replace") as lines:
        for line in lines:
            board = re.match(r"AB idx=(\d+) name='(.*)'", line)
            if board:
                index, name = int(board[1]), board[2]
                if strict and (name in boards or index in boards.values()):
                    raise ValueError(f"duplicate artboard {index} {name}")
                boards[name] = index
                cur = None
                continue
            # Separate the static pose so it cannot bleed into the last frame.
            marker = re.match(r"=== ab (\d+) (?:fr (\d+)|static) ===", line)
            if marker:
                cur = (int(marker[1]), int(marker[2]) if marker[2] else "static")
                if strict and cur in frames:
                    raise ValueError(f"duplicate sample {cur}")
                frames[cur] = []
            elif line.startswith("OP k="):
                if cur is not None:
                    frames[cur].append(line.strip())
                elif strict:
                    raise ValueError("operation outside a sample")
    return boards, frames

def numlist(s): return [float(x) for x in re.findall(r'[-+]?\d+\.?\d*(?:e[-+]?\d+)?',s)]

def opk(o):
    # 'OP k=N ...' — o[5] reads only the FIRST digit, so k=10 (clippop)
    # mis-parses as k=1 (moveTo) and injects a phantom verb into the next
    # drawPath. Parse the full integer.
    return int(o.split('k=')[1].split()[0])

def our_events(ops):
    """Op stream -> event list. k=6 pushmat=transform event; path ops accumulate;
    k=8 draw closes a draw record; k=9 clippush closes a clip record."""
    evs=[]; pend=[]
    def flush_draw():
        nonlocal pend
        trans=None; v=[]
        for p in pend:
            k=opk(p)
            if k==6:
                g=re.search(r'a=([-\d.e]+) b=([-\d.e]+) c=([-\d.e]+) d=([-\d.e]+) e=([-\d.e]+) g=([-\d.e]+)',p)
                if g: trans=tuple(round(float(g.group(i)),4) for i in range(1,7))
            elif 1<=k<=5:
                c=re.search(r'x1=([-\d.e]+) y1=([-\d.e]+) x2=([-\d.e]+) y2=([-\d.e]+) x3=([-\d.e]+) y3=([-\d.e]+)',p)
                if c:
                    allf=[round(float(c.group(i)),4) for i in range(1,7)]
                    verb=k-1 if k<4 else (2 if k==3 else (4 if k==4 else 5))
                    # semantic path geometry: emit the per-verb point arity
                    # gold's V-lines carry (move/line=1pt, quad=2pt, cubic=3pt,
                    # close=0pt) instead of the fixed 6-field wire record.
                    npairs={0:1,1:1,2:2,4:3,5:0}.get(verb,1)
                    coords=tuple(v for pi in range(npairs) for v in allf[pi*2:pi*2+2])
                    v.append((verb,coords))
        st=re.search(r'style=(\d+) color=(\w+) thick=([-\d.e]+).*eo=(\d)',pend[-1])
        evs.append(('draw',trans,tuple(v),(st.group(1),st.group(2).lower(),round(float(st.group(3)),4)) if st else None))
        pend=[]
    for o in ops:
        k=opk(o)
        pend.append(o)
        if k==8: flush_draw()
        elif k==9:
            # clip record: path ops since last marker + k=9
            v=[]
            for p in pend:
                pk=opk(p)
                if 1<=pk<=5:
                    c=re.search(r'x1=([-\d.e]+) y1=([-\d.e]+) x2=([-\d.e]+) y2=([-\d.e]+) x3=([-\d.e]+) y3=([-\d.e]+)',p)
                    if c: v.append(tuple(round(float(c.group(i)),4) for i in range(1,7)))
            evs.append(('clip',len(v)))
            pend=[]
        elif k==10:
            # clippop/restore — golden's clip model has no pop event; just
            # reset the accumulator so a trailing verb can't bleed forward.
            pend=[]
    # standalone transforms not consumed by a draw (e.g. artboard-level)
    return evs

def gold_events(body):
    evs=[]; cur_trans=None; cur_v=None; in_draw=False
    for line in body.split('\n'):
        s=line.strip()
        t=re.match(r'transform ([\d.\-]+) ([\d.\-]+) ([\d.\-]+) ([\d.\-]+) ([\d.\-]+) ([\d.\-]+)',s)
        if t:
            cur_trans=tuple(round(float(x),4) for x in t.groups()); continue
        if s.startswith('clipPath'):
            pts=int(re.search(r'verbs=(\d+)',s).group(1))
            evs.append(('clip',pts)); in_draw=False; continue
        d=re.match(r'drawPath (?:d=0x[0-9a-fA-F]+ )?style=(\d+) color=(\w+) thick=([\d.]+)',s)
        if d:
            in_draw=True; cur_v=[]
            evs.append(('draw',cur_trans,d.groups()[:3],[]))
            continue
        v=re.match(r'V (\d)\s*(.*)',s)
        if v and in_draw and evs and evs[-1][0]=='draw':
            nums=tuple(round(float(x),4) for x in numlist(v.group(2)))
            evs[-1][3].append((int(v.group(1)),nums))
    out=[]
    for e in evs:
        if e[0]=='draw': out.append(('draw',e[1],e[2],tuple(e[3])))
        elif e[0]=='clip': out.append(('clip',None,e[1]))
        else: out.append((e[0],))
    return out

def numeric_difference(field, names, expected, actual):
    if len(expected) != len(actual):
        return field + ".length", len(expected), len(actual)
    for name, left, right in zip(names, expected, actual):
        if not abs(left - right) <= 0.02:
            return field + "." + name, left, right


def event_difference(ge, oe):
    """Return the first differing field, reference value and candidate value."""
    if ge[0] != oe[0]:
        return "kind", ge[0], oe[0]
    if ge[0] == "clip":
        if ge[2] != oe[1]:
            return "clip.verbs", ge[2], oe[1]
        return None
    gt, ot = ge[1], oe[1]
    if (gt is None) != (ot is None):
        return "transform", gt, ot
    if gt is not None:
        diff = numeric_difference("transform", ("xx", "xy", "yx", "yy", "tx", "ty"), gt, ot)
        if diff:
            return diff
    gs, os_ = ge[2], oe[3]
    if gs is None or os_ is None:
        return "paint", gs, os_
    if gs[0] != os_[0]:
        return "paint.style", gs[0], os_[0]
    if gs[1].lower() != os_[1].lower():
        return "paint.color", gs[1], os_[1]
    if not abs(float(gs[2]) - float(os_[2])) <= 0.02:
        return "paint.thickness", gs[2], os_[2]
    gv, ov = ge[3], oe[2]
    if len(gv) != len(ov):
        return "path.verbs", len(gv), len(ov)
    for index, ((gverb, gc), (overb, oc)) in enumerate(zip(gv, ov)):
        if gverb != overb:
            return f"path[{index}].verb", gverb, overb
        # C++ can suppress trailing endpoints. Only compare recorded coordinates.
        if gverb == 5 or not gc:
            continue
        diff = numeric_difference(f"path[{index}]", ("x1", "y1", "x2", "y2", "x3", "y3"),
                                  gc, oc[:len(gc)])
        if diff:
            return diff


def events_match(g, o):
    return len(g) == len(o) and all(event_difference(a, b) is None for a, b in zip(g, o))

def compare_fixture(n, gdir='oracle/goldens/corpus', odir=None):
    gpath=f'{gdir}/{n}.txt'
    opath=f'{odir or os.environ.get("OPS_DIR","/tmp/corpus_ops")}/{n}.txt'
    if not (os.path.exists(gpath) and os.path.exists(opath)): return None
    gtxt=open(gpath,errors='replace').read()
    names=[l.split('name=',1)[1].strip() for l in gtxt.split('\n') if 'ARTBOARD' in l and 'name=' in l]
    parts=gtxt.split('--- frame 0 t=0.0333 ---')
    static_only='--- frame 0 t=0.0333 ---' not in gtxt
    abs_,frames=parse_ops(opath)
    if not abs_: return [('-', 'NO-OPS', [])]
    results=[]
    marks=[m for m in re.finditer(r'ARTBOARD \d+ name=[^\n]*',gtxt)] if static_only else []
    for ai,gname in enumerate(names):
        ab=abs_.get(gname)
        if ab is None: results.append((gname,'NO-AB',[])); continue
        if static_only and ai < len(marks):
            # Static-only golden: no '--- frame N ---' markers exist, so the
            # frame-join below sees an empty body and reports 0/0 — never a
            # pass, never a diff (HANDOFF §3.8). Compare the '--- static
            # t=0 ---' section as frame 0 instead.
            seg=gtxt[marks[ai].end():marks[ai+1].start() if ai+1<len(marks) else len(gtxt)]
            sm=re.search(r'--- static t=0 ---\s*\n(.*?)(?=\n--- |\Z)',seg,re.S)
            gframes={'0':sm.group(1) if sm else ''}
        else:
            body=parts[ai+1] if ai+1<len(parts) else ''
            secs=re.split(r'--- frame (\d+) t=[\d.]+ ---',body)
            gframes={'0':secs[0]}
            for i in range(1,len(secs)-1,2): gframes[secs[i]]=secs[i+1]
            # last frame's body bleeds the NEXT artboard's '--- static/sm0 ---'
            # prefix (parts[] ends at the next frame-0 marker, not section end).
            # Truncate every frame body at the first '---' marker line.
            for k in gframes: gframes[k]=gframes[k].split('---',1)[0]
        eq=tot=0; diffs=[]; ndbl=nreo=0
        for gn,gb in gframes.items():
            ge=gold_events(gb)
            if not ge: continue
            tot+=1
            cands=[(int(gn),False),(2*int(gn),True)]
            hit=None
            for cand,isdbl in cands:
                ops=frames.get((ab,cand))
                if ops is None: continue
                if events_match(ge,our_events(ops)):
                    hit='dbl' if isdbl else 'ok'; break
            if hit is None:
                for cand,isdbl in cands:
                    ops=frames.get((ab,cand))
                    if ops is None: continue
                    oe=our_events(ops)
                    if len(ge)==len(oe) and all(events_match([g],[o]) for g,o in zip(sorted(ge,key=str),sorted(oe,key=str))):
                        hit='reodbl' if isdbl else 'reo'; break
            if hit:
                eq+=1
                if 'dbl' in hit: ndbl+=1
                if 'reo' in hit: nreo+=1
            else: diffs.append(gn)
        tag=f' [{ndbl}dbl {nreo}reo]' if (ndbl or nreo) else ''
        results.append((gname,f'{eq}/{tot}{tag}',diffs[:4]))
    return results

if __name__=='__main__':
    allrows={}
    for n in sys.argv[1:]:
        r=compare_fixture(n)
        if r: allrows[n]=r
    for n,res in allrows.items():
        for gname,ver,d in res: print(f'{n} [{gname}]: {ver} {d if d else ""}')
    full=sum(1 for res in allrows.values() for _,v,_ in res if v and '/' in str(v) and v.split('/')[0]==v.split('/')[1] and int(v.split('/')[1])>0)
    print(f'fixtures:{len(allrows)} ab-stream-equal:{full}')
