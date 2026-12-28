import sys,os,time,types,ctypes,json,random
R=os.path.abspath(os.path.dirname(__file__)+"/../../.."); S=os.environ["OBJ_STRESS_WORK"]
sys.path[:0]=[R+"/tools",R+"/tools/moteur-rust-etape0"]
import reference as ref
from objekat_cli import ObjekatError
L=ctypes.CDLL("/usr/lib/libproc.dylib")
def ru(pid):
    b=(ctypes.c_uint64*64)(); L.proc_pid_rusage(pid,4,b)
    # uuid = 2 mots ; temps en ticks mach (24 MHz)
    return dict(cpu=(b[2]+b[3])*125/3/1e9,foot=b[9]/1e6,instr=b[31]/1e9,cyc=b[32]/1e9)
class Run:
    def __init__(s,eng,tag,bs=256,extra="",app=None):
        os.environ["OREF_AUDIO"]="--virtual-audio=sr:48000,bs:%d"%bs; os.environ["OREF_ARGS"]=("--engine=rust " if eng=="rust" else "--engine=tracktion ")+"--virtual-midi "+extra
        os.environ["OREF_VENDORS"]="1"; os.environ["OBJ_AUDIO_PROBE"]="1"
        s.eng=eng; s.a=ref.App(types.SimpleNamespace(app=app or os.environ["OBJ_STRESS_APP"],work=S,tag="P",jobs=1),tag)
    def __enter__(s): s.c=s.a.__enter__(); s.pid=s.a.p.pid; return s
    def __exit__(s,*e): return s.a.__exit__(*e)
    def __call__(s,n,**p): return s.c.send(n,p or None)
    def st(s): return s("perf.audio_probe",action="stats")
    def alive(s): return s.a.p.poll() is None
    def open(s,path):
        w=len(s.st()["fit_ms"]) if s.eng=="rust" else 0; t=time.time(); s("project.open",path=path)
        while 1:
            try: s("wait_idle"); s("object.list"); break
            except ObjekatError as e:
                if "loading" not in str(e) and "busy" not in str(e): raise
                time.sleep(.05)
        t1=time.time()-t
        if s.eng=="rust":
            while 1:
                x=s.st()
                if x["ready"] and len(x["fit_ms"])>w: break
                time.sleep(.05)
        return t1,time.time()-t
    def settle(s,n=5): time.sleep(n)
    def cost(s,n):
        a=ru(s.pid); t=time.time(); time.sleep(n); b=ru(s.pid); t=time.time()-t
        return {"cpu":100*(b["cpu"]-a["cpu"])/t,"gcyc":(b["cyc"]-a["cyc"])/t,"foot":b["foot"]}
