# Offline reader for the RE Engine type database (v70) embedded in a game exe.
# usage: tdb.py <exe> find <regex>         list type names matching
#        tdb.py <exe> show <full name>     fields + methods of a type
#        tdb.py <exe> grep <regex>         types having a field/method name matching
import sys, mmap, struct, re, pickle, os
exe, cmd, arg = sys.argv[1], sys.argv[2], sys.argv[3]
f = open(exe,'rb'); d = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
base = d.find(b'TDB\x00\x46\x00\x00\x00')
assert base >= 0, 'no TDB v70'
H = struct.unpack_from('<22I', d, base)
nTypes, nMeth, nFields, nTI, nFI, nMI = H[3], H[4], H[5], H[6], H[7], H[8]
P = struct.unpack_from('<18Q', d, base+0x58)
ty, ti, md, mi, fd, fi = (base+P[i] for i in (1,2,3,4,5,6))
sp = base + P[15]
def s(o):
    a = sp+o; e = d.find(b'\0', a, a+400)
    return d[a:e].decode('utf8','replace')
def q(t,i): return struct.unpack_from('<Q', d, ty+t*0x50+i*8)[0]
def impl(t): return (q(t,1)>>36)&0x3ffff
def parent(t): return (q(t,0)>>18)&0x3ffff
def decl(t): return (q(t,0)>>36)&0x3ffff
_full = {}
def name(t, depth=0):
    if depth==0 and t in _full: return _full[t]
    i = impl(t)
    if t<0 or t>=nTypes or i>=nTI: return '?'
    no, nso = struct.unpack_from('<II', d, ti+i*0x30)
    ns, nm = s(nso), s(no)
    dt = decl(t)
    if ns=='' and dt not in (0,t) and depth<8: r = name(dt,depth+1)+'.'+nm
    elif ns: r = ns+'.'+nm
    else: r = nm
    if depth==0: _full[t]=r
    return r
def fields(t):
    i = impl(t)
    if i>=nTI: return []
    n = struct.unpack_from('<I', d, ti+i*0x30+20)[0]
    f0 = q(t,5)>>32
    out=[]
    for k in range(f0, f0+n):
        fq = struct.unpack_from('<Q', d, fd+k*8)[0]
        x = (fq>>18)&0x3ffff
        if x>=nFI: continue
        flags, ft, no = struct.unpack_from('<III', d, fi+x*12)
        out.append(('', name(ft&0x3ffff) if (ft&0x3ffff)<nTypes else hex(ft), s(no&0xfffffff)))
    return out
cache = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'mbt.pkl')
def methods_by_type():
    if os.path.exists(cache): return pickle.load(open(cache,'rb'))
    m = {}
    for k in range(nMeth):
        a = struct.unpack_from('<Q', d, md+k*16)[0]
        idx = (a>>18)&0x3ffff
        nm = s(struct.unpack_from('<I', d, mi+idx*12+8)[0]) if idx<nMI else '?'
        m.setdefault(a&0x3ffff, []).append(nm)
    pickle.dump(m, open(cache,'wb')); return m
if cmd=='find':
    rx = re.compile(arg, re.I)
    for n in sorted({name(t) for t in range(nTypes)}):
        if rx.search(n): print(n)
elif cmd=='show':
    M = methods_by_type()
    for t in range(nTypes):
        if name(t)==arg:
            print('%s  (type %#x, base %s)' % (arg, t, name(parent(t))))
            for st,ft,fn in fields(t): print('    %s%s %s' % (st,ft,fn))
            for mn in M.get(t,[]): print('    method', mn)
            break
    else: print('not found:', arg)
elif cmd=='grep':
    rx = re.compile(arg, re.I); M = methods_by_type()
    lim = int(sys.argv[4]) if len(sys.argv)>4 else 80; c=0
    for t in range(nTypes):
        hits = [fn for _,_,fn in fields(t) if rx.search(fn)] + ['%s()'%mn for mn in M.get(t,[]) if rx.search(mn)]
        if hits and not name(t).startswith(('System.','via.')) :
            print(name(t), '::', ', '.join(sorted(set(hits))[:8])); c+=1
            if c>=lim: break
