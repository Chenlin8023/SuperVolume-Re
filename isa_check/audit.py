#!/usr/bin/env python3
# isa 终审断言 v2（AGENTS 硬规则 2）：arm64e 切片 __objc_data isa 必须 auth>0 plain=0
import struct

def arm64e(path):
    d = open(path, 'rb').read()
    nfat = struct.unpack_from('>I', d, 4)[0]
    off = 8
    for _ in range(nfat):
        ct, cs, o, s, al = struct.unpack_from('>IIIII', d, off)
        if cs == 0x80000002:
            return d[o:o + s]
        off += 20
    return None

def parse(sl):
    ncmds = struct.unpack_from('<I', sl, 16)[0]
    o = 32
    segs = {}
    sections = {}
    for _ in range(ncmds):                     # 硬上限
        cmd, size = struct.unpack_from('<II', sl, o)
        if size < 8 or o + size > len(sl):
            break
        if cmd == 0x19:
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from('<QQQQ', sl, o + 24)
            segname = sl[o + 8:o + 24].rstrip(b'\x00').decode()
            segs[segname] = (vmaddr, fileoff, filesize)
            nsects = struct.unpack_from('<I', sl, o + 64)[0]
            so = o + 72
            for i in range(nsects):
                sname = sl[so:so + 16].rstrip(b'\x00').decode('latin-1')
                sseg = sl[so + 16:so + 32].rstrip(b'\x00').decode('latin-1')
                addr, sz = struct.unpack_from('<QQ', sl, so + 32)
                sections[sseg + ',' + sname] = (addr, sz)
                so += 80
        o += size
    return segs, sections

for n, hasdata in [('isa_check/SuperVolume.dylib', True),
                   ('isa_check/SuperVolumePrefs', True),
                   ('isa_check/SVInjectionSync', False)]:
    sl = arm64e(n)
    segs, sections = parse(sl)
    if hasdata:
        vm, fo, sz = segs['__DATA']
        od_vm, od_sz = sections['__DATA,__objc_data']
        base = fo + (od_vm - vm)
        auth = plain = 0
        for i in range(od_sz // 40):
            isa = struct.unpack_from('<Q', sl, base + i * 40)[0]
            if isa:
                if isa >> 63:
                    auth += 1
                else:
                    plain += 1
        ok = 'PASS' if (plain == 0 and auth > 0) else 'FAIL'
        print('%s: isa total=%d auth=%d plain=%d -> %s' % (n, auth + plain, auth, plain, ok))
    else:
        print('%s: arm64e slice ok (daemon has no own ObjC classes)' % n)
    open(n + '.arm64e', 'wb').write(sl)

d = open('isa_check/SVInjectionSync.arm64e', 'rb').read()
print('daemon entitlements:', 'present OK' if b'platform-application' in d else 'MISSING BAD')
t = open('isa_check/SuperVolume.dylib.arm64e', 'rb').read()
print('dylib substrate form:', 'roothide jbroot OK' if b'.jbroot/usr/lib/libsubstrate.dylib' in t else 'CHECK!')
print('dylib no /var/jb literal:', 'OK' if b'/var/jb' not in t else 'VIOLATION')
