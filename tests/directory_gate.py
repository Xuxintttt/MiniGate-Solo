# Signed-panel group tests. Run only on synthetic data owned by the regular user.
import ctypes as ct, os, tempfile, subprocess as sp, sys
from pathlib import Path
lib=ct.CDLL(sys.argv[1])
assert all(lib.mg_member(os.getpid(),i)==0 for i in (0,1))
def acl(p,mark,act):return lib.mg_acl(os.fsencode(p),mark,act)
def desc(p):return sp.check_output(['/bin/ls','-led',str(p)],text=True).splitlines()[1:]
fixture=tempfile.TemporaryDirectory(prefix='.MiniGate-Test-',dir=Path.home())
with fixture as tmp:
    root=Path(tmp)
    for name in ['普通','ChatGPT 目录','Claude (folder)','共同保护']:
        p=root/name
        p.mkdir(mode=0o700)
        sub=p/'nested';sub.mkdir(mode=0o700)
        (sub/'marker').write_bytes(b'local-check')
        # Preserve a pre-existing non-MiniGate ACL.
        sp.run(['/bin/chmod','+a','everyone deny delete',p],check=True)
        before=desc(p)
        assert before and 'deny delete' in before[0]
        for i in (0,1):
            assert acl(p,i,0)==0
            assert acl(p,i,1)==1
            assert acl(p,i,1)==1
            assert acl(p,i,0)==1
        assert len(desc(p))==3
        assert (sub/'marker').read_bytes()==b'local-check'
        assert acl(p,0,-1)==0 and acl(p,1,0)==1
        assert acl(p,1,-1)==0 and acl(p,0,0)==0
        assert desc(p)==before
        assert not desc(sub) and not desc(sub/'marker')
        sp.run(['/bin/chmod','-a#','0',p],check=True)
    link=root/'link'
    link.symlink_to(p,target_is_directory=True)
    assert acl(link,0,1)<0 and acl(p,0,0)==0
    assert acl(p,8,1)<0 and acl(p,1,9)<0
    print('PASS: 4 directory layouts, deny entries, no duplicates, own rules only, independent removal, exact original ACL restoration, no child mutations, symlink and malformed input rejected')
assert not Path(tmp).exists()
print('Synthetic ACL fixture removed')
