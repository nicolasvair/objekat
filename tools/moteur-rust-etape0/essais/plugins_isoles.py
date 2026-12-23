# Chaque plugin des vrais projets, avec un état réel : dans le processus, puis isolé (--isole). Même son ? combien coûte l'appel ?
#   OP_WORK=DIR [OP_PLUG=DIR/plug] ./essais/plugins_isoles.py [nom ...]      (la liste vient de `plugins.py list`)
import json,os,sys,subprocess,uuid
from concurrent.futures import ThreadPoolExecutor
H=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,H+"/.."); import reference as ref, numpy as np
W=os.environ["OP_WORK"]; D=os.environ.get("OP_PLUG",W+"/plug"); BIN=H+"/../../moteur-rust-proto/build/op-proto"; os.makedirs(D,exist_ok=True)
def go(a):
    i,x=a; q=dict(x["plugin"]); q.pop("sidechain",None); synth="Synths" in q["identifier"] or "aumu" in q["identifier"]
    src=W+"/ref/projects/"+("midi/midi" if synth else "clip_brut/clip_brut")+".objekat"; p=json.load(open(src))
    if synth: p["items"][0]["instruments"]=[q]
    else: p["stems"][-1 if p["stems"][-1]["name"]=="Main" else 0]["plugins"]=[q]
    f=os.path.dirname(src)+"/_iso_%d_%d.objekat"%(os.getpid(),i); json.dump(p,open(f,"w")); o=[]
    try:
        for t,more in (("L1",[]),("L2",[]),("I",["--isole=1"])):
            v=D+"/%d_%s.wav"%(i,t); s=subprocess.run([BIN,"render",f,v,"--seconds=5","--block=512"]+more,capture_output=True,text=True,timeout=120)
            if s.returncode: return x["key"],"ÉCHEC %s %d %s"%(t,s.returncode,s.stderr[-160:])
            o.append(ref.read(v)[0])
        g=lambda a,b: max(ref.db(np.abs(a-b).max()),-200.) if a.shape==b.shape else 99.
        return x["key"],g(o[0],o[1]),g(o[0],o[2]),ref.db(np.abs(o[0]).max())
    except Exception as e: return x["key"],"ÉCHEC "+str(e)[:200]
    finally: os.remove(f)
L=[(i,x) for i,x in enumerate(json.load(open(D+"/list.json"))) if not sys.argv[1:] or any(n in x["key"] for n in sys.argv[1:])]
with ThreadPoolExecutor(3) as e: R=list(e.map(go,L))
for r in R:
    if isinstance(r[1],str): print("ÉCHEC   ",r[0],r[1]); continue
    ok="muet     " if r[3]<-100 else "identique" if r[2]<=-140 else "aléatoire" if r[1]>-120 and r[2]<=r[1]+3 else "DIFFÉRENT"
    print(ok,"%-40s local/local %7.1f  local/isolé %7.1f  niveau %.1f"%r)
