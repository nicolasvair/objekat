# vrais projets : leurs objets, courbes, groupes, fondus et envois ; sans plugins externes, MIDI, inversions ni boucles de groupe
import json,os,sys,shutil,types,glob,subprocess
R=os.getcwd()+"/../moteur-rust-etape0"; sys.path.insert(0,R); import reference as ref, numpy as np
S=os.environ["OP_WORK"]   # dossier de travail : dd-main/ (app Release de main) et ref/ (références)
D=S+"/reel"; n,src,end=sys.argv[1],sys.argv[2],float(sys.argv[3])
os.makedirs(D+"/"+n,exist_ok=True); p=json.load(open(src)); home=os.path.dirname(src); miss=[]
ok=lambda q: q.get("identifier") in ("objGainStage","objGainPanMute","compressor")
def it(i):
    k=i["kind"]; t=k["type"]
    if t not in ("clip","group","aux") or k.get("isReversed"): return None
    i["plugins"]=[q for q in i.get("plugins",[]) if ok(q)]; i["instruments"]=[]
    for s in i.get("sends",[]): s["plugins"]=[]
    i["automation"]=[l for l in i.get("automation",[]) if l["param"]["type"]!="speed"]
    if t=="group": i["loopEnabled"]=False; k["children"]=[c for c in map(it,k["children"]) if c]
    if t=="clip":
        f=k["filePath"]
        if not os.path.isabs(f):
            q=D+"/"+n+"/"+f; os.makedirs(os.path.dirname(q),exist_ok=True)
            if os.path.exists(home+"/"+f): os.path.exists(q) or shutil.copy(home+"/"+f,q)
            else: miss.append(f); return None
        elif not os.path.exists(f): miss.append(f); return None
    return i
p["items"]=[i for i in map(it,p["items"]) if i]
for s in p["stems"]: s["plugins"]=[]
a=D+"/%s/avant.objekat"%n; b=D+"/%s/%s.objekat"%(n,n); json.dump(p,open(a,"w")); out=D+"/%s/M.wav"%n
o=types.SimpleNamespace(app=S+"/dd-main/Build/Products/Release/objekat.app",work=S+"/ref",tag="R",jobs=1)
for f in (b,out):
    if os.path.exists(f): os.remove(f)
with ref.App(o,"R"+n) as c:
    c.send("project.open",{"path":a}); c.send("wait_idle"); c.send("project.save_as",{"path":b})
    j=c.send("export.run",{"path":out,"format":"wav","sample_rate":48000,"bit_depth":24,"dithering":False,"start":0,"end":end,"background":True}); c.send("job.wait",{"id":j["job_id"],"timeout_ms":240000})
q=subprocess.run(["build/op-proto","render",b,D+"/%s/rust.wav"%n,"--seconds=%g"%end,"--block=512","--compat"],capture_output=True,text=True); print(n,"absents",len(miss),q.stdout.strip()[:260],q.stderr[-200:])
r=ref.read(out)[0]; x=ref.read(D+"/%s/rust.wav"%n)[0]; print(r.shape,x.shape,"niveau %.1f"%ref.db(np.abs(r).max()),ref.diff(r,x)); e=np.abs(r-x).max(0); w=np.nonzero(e>1e-5)[0]
if len(w): g=np.split(w,np.nonzero(np.diff(w)>2000)[0]+1); print(len(w),"éch.",len(g),"zones",[(round(int(a[0])/48000,4),len(a),round(ref.db(e[a[0]:a[-1]+1].max()),1)) for a in g][:25])
