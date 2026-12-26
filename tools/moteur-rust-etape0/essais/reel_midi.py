# vrais projets, leurs notes : chaque porteur d'instrument (objet ou groupe) devient un projet à lui, son synthé remplacé par le DLS d'Apple,
# sans audio, effets ni envois ; rendu par l'app et par le prototype (--compat), puis comparé.   OP_WORK=DIR reel_midi.py CHEMIN...
import json,os,sys,types,subprocess,uuid
from concurrent.futures import ThreadPoolExecutor
R=os.path.dirname(os.path.abspath(__file__))+"/.."; sys.path.insert(0,R); import reference as ref, numpy as np
S=os.environ["OP_WORK"]; D=S+"/reel_midi"; os.makedirs(D,exist_ok=True); BIN=R+"/../moteur-rust-proto/build/op-proto"; MAX=60
EMPTY=json.load(open(S+"/ref/projects/midi/midi.objekat"))["items"][0]; dls=EMPTY["instruments"]
def hosts(i):
    if i.get("instruments") or i.get("zoneInstruments"): yield i; return
    for c in i["kind"].get("children",[]): yield from hosts(c)
def bare(i,d,top=True):
    if i["kind"]["type"] not in ("group","midiClip"): return None
    i["startTime"]-=d; i["plugins"]=[]; i["sends"]=[]; i.pop("instruments",0); i.pop("zoneInstruments",0)
    if top: i["instruments" if i["kind"]["type"]=="midiClip" else "zoneInstruments"]=dls; i["lane"]=0
    if "children" in i["kind"]: i["kind"]["children"]=[c for c in (bare(c,d,False) for c in i["kind"]["children"]) if c]
    return i
def count(i): return len(i["kind"].get("notes",[]))+sum(map(count,i["kind"].get("children",[])))
jobs=[]
for f in sys.argv[1:]:
    src=json.load(open(f)); k=0
    for i in [h for x in src["items"] for h in hosts(x)]:
        i=bare(i,i["startTime"]-.2137); n=count(i)
        if not n: continue
        p={q:v for q,v in src.items() if q not in ("items","objectDefinitions","fxLinks","markers")}; p["items"]=[i]
        for s in p["stems"]: s["plugins"]=[]
        name="%s_%d"%("".join(c if c.isalnum() else "_" for c in os.path.basename(f)[:-8]),k); k+=1; json.dump(p,open("%s/%s.avant.objekat"%(D,name),"w")); jobs.append((name,n,min(MAX,int(i["duration"])+3)))
def go(j):
    n,notes,end=j; a,b,out,x="%s/%s.avant.objekat"%(D,n),"%s/%s.objekat"%(D,n),"%s/%s.M.wav"%(D,n),"%s/%s.R.wav"%(D,n)
    if not os.path.exists(out): export(n,a,b,out,end)
    for k in (0,1):
        e,w,r=play(b,x,end,k,out)
        if not len(w): break
    return "%-26s %4d notes %3d s  niveau %6.1f  écart %7.1f dBFS  rang %d  %s"%(n,notes,end,ref.db(np.abs(r).max()),ref.db(e.max()),k,"" if not len(w) else "1er %d, %d éch."%(w[0],len(w)))
def export(n,a,b,out,end):
    if os.path.exists(b): os.remove(b)
    with ref.App(types.SimpleNamespace(app=S+"/dd-main/Build/Products/Release/objekat.app"),"rm"+n) as c:
        c.send("project.open",{"path":a}); c.send("wait_idle"); c.send("project.save_as",{"path":b})
        q=c.send("export.run",{"path":out,"format":"wav","sample_rate":48000,"bit_depth":24,"dithering":False,"start":0,"end":end,"background":True}); c.send("job.wait",{"id":q["job_id"],"timeout_ms":240000})
# la modulation du DLS dépend du rang de création de l'instance dans le processus, que l'app ne montre pas : premier ou suivant.
def play(b,x,end,k,out):
    p=json.load(open(b))
    if k: q=json.loads(json.dumps(EMPTY)); q["id"]=str(uuid.uuid4()).upper(); q["instruments"][0]["id"]=str(uuid.uuid4()).upper(); q["kind"]["notes"]=[]; p["items"].insert(0,q)
    t=x[:-4]+".objekat"; json.dump(p,open(t,"w")); q=subprocess.run([BIN,"render",t,x,"--seconds=%d"%end,"--block=512","--compat"],capture_output=True,text=True)
    if q.returncode: raise RuntimeError(q.stderr[-300:])
    r=ref.read(out)[0]; y=ref.read(x)[0]; k=min(r.shape[1],y.shape[1]); e=np.abs(r[:,:k]-y[:,:k]).max(0); return e,np.flatnonzero(e>1e-5),r
with ThreadPoolExecutor(3) as ex:
    for r in ex.map(go,jobs): print(r,flush=True)
