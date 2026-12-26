# La fenêtre de chaque plugin relevé (plugins.py list), créée dans l'hôte sans être montrée : taille, dessin, réglage remonté.   OP_PLUG=DIR OP_WORK=DIR essais/editeurs.py
import json,os,subprocess
from concurrent.futures import ThreadPoolExecutor
P=os.environ["OP_PLUG"]+"/"; W=os.environ["OP_WORK"]+"/ref/projects/"; L=json.load(open(P+"list.json")); B=os.path.dirname(os.path.abspath(__file__))+"/../../moteur-rust-proto/build/op-proto"
def one(i):
    if L[i]["plugin"]["name"].startswith("UAD Tele"): return {"name":L[i]["key"],"error":"écarté : sans carte UAD, il ouvre une alerte bloquante, visible à l'écran"}
    q=dict(L[i]["plugin"]); q.pop("sidechain",None); y="Synths" in q["identifier"]; src=W+("midi/midi" if y else "clip_brut/clip_brut")+".objekat"; p=json.load(open(src))
    if y: p["items"][0]["instruments"]=[q]
    else: p["stems"][0]["plugins"]=[q]
    f=os.path.dirname(src)+"/_ed%d_%d.objekat"%(os.getpid(),i); json.dump(p,open(f,"w"))
    try: s=subprocess.run([B,"editeurs",f],capture_output=True,text=True,timeout=60); r=[json.loads(l) for l in s.stdout.splitlines() if l.startswith("{")]; return r[0] if r else {"name":L[i]["key"],"error":"code %d"%s.returncode}
    except subprocess.TimeoutExpired: return {"name":L[i]["key"],"error":"60 s sans réponse"}
    finally: os.remove(f)
with ThreadPoolExecutor(4) as e: R=list(e.map(one,range(len(L))))
good=lambda r:r.get("ok") and r["w"]>50 and r["h"]>50 and r["colors"]>8
for r in sorted(R,key=lambda r:bool(good(r))): print("ok " if good(r) else "?? ",r["name"][:30].ljust(30),r.get("error") or "%dx%d, %d couleurs, ouverte en %d ms, réglage %.2f ms, vivant %d"%(r["w"],r["h"],r["colors"],r["open_ms"],r["touch_ms"],r["alive"]))
T=[r["touch_ms"] for r in R if r.get("touch_ms",-1)>=0]; print(sum(map(bool,map(good,R))),"/",len(R),"fenêtres dessinées ; montrées à l'écran :",sum(r.get("on_screen",0)+r.get("window_visible",0) for r in R),"; réglage remonté pour",len(T),", pire %.1f ms"%max(T))
