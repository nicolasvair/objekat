"""Fuzz hors ligne du moteur : A joue, saute, boucle, devient B puis C, revient. Une fois sur deux, « Latence complexe » : latences, sorties et écoutes au hasard. fuzz.py EXE GRAINE0 N JOBS [mutations]"""
import sys,os,json,random,subprocess,time,resource,copy
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__))); import mut, latences, numpy as np
from concurrent.futures import ThreadPoolExecutor
exe,s0,N,J=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]),int(sys.argv[4]); M=int(sys.argv[5]) if len(sys.argv)>5 else 4
W=os.environ["OBJ_STRESS_WORK"]+"/w"; os.makedirs(W,exist_ok=True); limit=float(os.environ.get("LIMITE","45"))
def one(s):
    r=random.Random(s); base=r.choice(mut.FILES); d=mut.load(base); h=[os.path.basename(base)[:-8]]; fs=[]; rr=random.Random("latence %d"%s); on=rr.random()<.5
    for k in range(3):
        if k: d=copy.deepcopy(d)
        h.append(mut.mutate(d,r,r.randint(1,M)))
        if on:
            try: d=latences.lay(d,rr)
            except Exception: pass
        f=W+"/%d_%d.objekat"%(s,k); json.dump(d,open(f,"w")); fs.append(f)
    ev=[]; t=0; sr=48000
    for _ in range(12):
        t+=r.choice([0,1,37,512,4000,9000]); q=r.random()
        if q<.35: ev.append("%d %s %d"%(t,r.choice(["play","seek"]),r.choice([0,r.randint(0,4*sr),-sr,int(1e10),r.randint(0,sr)])))
        elif q<.5: a=r.choice([0,r.randint(0,3*sr),-sr]); ev.append("%d loop %d %d"%(t,a,a+r.choice([0,1,3,200,sr,-5])))
        elif q<.85: ev.append("%d edit %s"%(t,r.choice(fs)))
        else: ev.append("%d stop"%t)
    if on: ev=[z for e in ev for z in ([e,"%s %s %d %s"%(e.split()[0],rr.choice(["listen","unlisten"]),rr.randint(-1,3),rr.choice(["0","3 2","keys","31"]))] if rr.random()<.6 else [e])]
    ev.insert(0,"0 play 0"); o=W+"/%d.f32"%s
    cmd=[exe,"session",fs[0],"--device=offline","--sr=%d"%r.choice([44100,48000,96000]),"--block=%d"%r.choice([32,64,256,512]),"--session-block=512","--input=silence","--seconds=1.6","--script="+"; ".join(ev),"--out="+o]+(["--complex=1","--pairs=3","--block=%d"%rr.choice(latences.BLOCKS),"--input-latency=%d"%rr.choice(latences.SIZES)] if on else [])
    t0=time.time(); p=subprocess.Popen(cmd,stdout=subprocess.PIPE,stderr=open(W+"/%d.err"%s,"w")); peak=0; why=None
    import threading; buf=[]; th=threading.Thread(target=lambda:buf.append(p.stdout.read())); th.start()
    while p.poll() is None:
        time.sleep(.1)
        if time.time()-t0>limit: why="GEL"; 
        elif int(time.time()*10)%5==0:
            m=int((os.popen("ps -o rss= -p %d"%p.pid).read().strip() or 0))/1e6; peak=max(peak,m)
            if m>4: why="MEMOIRE %.1f Go"%m
        if why: subprocess.run(["sample",str(p.pid),"1","-file",W+"/%d.sample"%s],capture_output=True); p.kill(); break
    p.wait(); th.join()
    if not why and p.returncode not in(0,): why="CODE %d"%p.returncode
    if not why:
        x=np.fromfile(o,"<f4") if os.path.exists(o) else np.zeros(0)
        if not len(x): why="VIDE"
        elif not np.isfinite(x).all(): why="NaN/Inf %d"%(~np.isfinite(x)).sum()
    if os.path.exists(o): os.remove(o)
    if not why:
        for f in fs+[W+"/%d.err"%s]: os.remove(f)
    return s,why,h,time.time()-t0,peak,cmd
bad={}
with ThreadPoolExecutor(J) as ex:
    for s,why,h,dt,m,cmd in ex.map(one,range(s0,s0+N)):
        if why:
            e=[l for l in open(W+"/%d.err"%s,errors="replace").read().splitlines() if "panic" in l or "ERROR" in l or "runtime error" in l or l.startswith(("assert","pas de"))][:2]
            print(s,why,"%.0fs"%dt,"%.1fGo"%m,h,e,flush=True); json.dump(cmd,open(W+"/%d.cmd"%s,"w")); bad[why.split()[0]]=bad.get(why.split()[0],0)+1
print("graines %d..%d :"%(s0,s0+N-1),bad or "rien")
