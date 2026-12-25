"""Mauvais traitements dans l'app entière. app.py MOTEUR [cas...]"""
import sys; sys.path.insert(0,__import__("os").path.dirname(__import__("os").path.abspath(__file__)))
from lib import *
import shutil,threading,numpy as np,mut,signal
from concurrent.futures import ThreadPoolExecutor
eng=sys.argv[1]; P=lambda n:next(f for f in mut.FILES if f.endswith("/%s.objekat"%n))
def cp(n,tag):
    D="/tmp/app_%s_%s"%(eng,tag); shutil.rmtree(D,ignore_errors=True); shutil.copytree(os.path.dirname(P(n)),D); return D,D+"/"+n+".objekat"
def files(D):
    return [os.path.join(a,x) for a,_,b in os.walk(D) for x in b if x.endswith((".wav",".aif",".flac"))]
def bloc(n):
    def f():
        D,p=cp("dense","bloc%d"%n)
        with Run(eng,"b%s%d"%(eng[0],n),bs=n) as q:
            q.open(p); q("perf.audio_probe",action="reset"); q("transport.play",seconds=0.0); time.sleep(3); q("transport.stop")
            if eng!="rust": return "vivant"
            q("perf.audio_probe",action="dump",path=D+"/d.f32"); x=np.fromfile(D+"/d.f32","<f4"); return "vivant, son %.4f, manqués %s"%(np.sqrt(np.mean(x**2)),q.st().get("missed"))
    return f
def T(q,n,**p):
    try: return q(n,**p)
    except ObjekatError as e: return {}
def fuite():
    D,p=cp("dense","fuite"); D2,p2=cp("effets","fuite2"); m=[]
    with Run(eng,"f"+eng[0]) as q:
        for k in range(72):
            q.open(p if k%2 else p2); q("transport.play",seconds=0.0); time.sleep(.3); q("transport.stop")
            if k in(3,9,23,47,71): m.append(ru(q.pid)["foot"])
        import subprocess; t=len(subprocess.run(["ps","-M",str(q.pid)],capture_output=True,text=True).stdout.splitlines())
    return "mémoire après 4/10/24/48/72 ouvertures : %s Mo, %d fils"%([round(x) for x in m],t)
def disparait():
    D,p=cp("dense","disp")
    with Run(eng,"d"+eng[0]) as q:
        q.open(p); q("transport.play",seconds=0.0); time.sleep(.5); F=files(D)
        for f in F[::2]: os.truncate(f,60)
        for f in F[1::2]: os.remove(f)
        time.sleep(1.5); i=q("object.list"); i=i.get("objects",i); T(q,"object.split_at",id=i[0]["id"],seconds=.7) if i else 0; time.sleep(1); q("transport.play",seconds=0.0); time.sleep(1); return "vivant, %d fichiers retirés"%len(F)
def quitte():
    out=[]
    for k in range(5):
        D,p=cp("dense","quit%d"%k); r=Run(eng,"q%s%d"%(eng[0],k)); r.__enter__(); r.open(p); r("transport.play",seconds=0.0)
        j=r("export.run",path=D+"/e.wav",format="wav",bit_depth=24,start=0,end=60,background=True); time.sleep(.03*k); r.a.p.send_signal(signal.SIGTERM) if k<2 else None
        if k>=2:
            try: r("app.quit") if k==3 else r("edit.undo")
            except Exception as e: pass
        t=time.time(); r.__exit__(None,None,None); out.append((r.a.p.returncode,round(time.time()-t,1)))
    return "codes et durées de sortie %s"%out
def onglets():
    D,p=cp("dense","ong"); D2,p2=cp("effets","ong2")
    with Run(eng,"o"+eng[0]) as q:
        q.open(p); q("transport.play",seconds=0.0); J=[]
        for k in range(12):
            x=T(q,"export.run",path=D+"/e%d.wav"%len(J),format="wav",bit_depth=24,start=0,end=20,background=True) if len(J)<3 else {}
            if "job_id" in x: J.append(x["job_id"])
            try: q("tab.open",path=p2 if k%2 else p)
            except ObjekatError as e: pass
            B=q("tab.list")["tabs"]
            try: q("tab.select",id=B[k%len(B)]["id"]); q("transport.play",seconds=.1*k)
            except ObjekatError as e: pass
            if len(B)>4:
                try: q("tab.close",id=B[-1]["id"],force=True)
                except ObjekatError: pass
        R=[]
        for j in J:
            try: R.append(str(q("job.wait",id=j).get("state","fini"))[:20])
            except ObjekatError as e: R.append(str(e)[:60])
        return "vivant, exports %s, tailles %s"%(R,[os.path.getsize(D+"/e%d.wav"%k) if os.path.exists(D+"/e%d.wav"%k) else 0 for k in range(3)])
def reglages():
    D,p=cp("dense","regl")
    with Run(eng,"r"+eng[0]) as q:
        q.open(p); q("transport.play",seconds=0.0); w=0
        for k in range(14):
            t=time.time()
            try: q("audio.set_buffer_size",frames=[64,1024,32,2048,256][k%5]) if k%3 else q("audio.set_sample_rate",sample_rate=[44100,96000,48000][k%9//3])
            except ObjekatError as e: pass
            w=max(w,time.time()-t); T(q,"edit.undo") if k%2 else None; time.sleep(.15)
        return "vivant, pire attente %.1f s"%w
def rafale():
    # 4 clients à la fois, des milliers de gestes sans attendre
    D,p=cp("dense","raf")
    with Run(eng,"z"+eng[0]) as q:
        q.open(p); q("transport.play",seconds=0.0); i=q("object.list"); i=[x["id"] for x in i.get("objects",i)]; t=time.time(); n=0
        while time.time()-t<25:
            q("object.move",id=i[n%len(i)],start=(n%50)*.02); q("transport.seek",seconds=(n%30)*.1)
            if n%5==0: q("edit.undo")
            n+=1
        x=q.st() if eng=="rust" else {}; return "vivant, %d gestes en 25 s, manqués %s, mémoire %.0f Mo"%(3*n,x.get("missed"),ru(q.pid)["foot"])
C=dict(bloc8192=bloc(8192),bloc16384=bloc(16384),bloc1=bloc(1),bloc4097=bloc(4097),fuite=fuite,disparait=disparait,quitte=quitte,onglets=onglets,reglages=reglages,rafale=rafale)
def go(n):
    t=time.time()
    try: r=C[n]()
    except Exception as e: r="*** "+repr(e)[:260]
    return "%-10s %4.0f s  %s"%(n,time.time()-t,r)
with ThreadPoolExecutor(3) as ex:
    for l in ex.map(go,sys.argv[2:] or C): print(l,flush=True)
