# Quel objet d'un vrai projet diffère ? Chaque objet de premier niveau, seul, stems nus, dans les deux moteurs (2e export de l'app).
#   OP_WORK=DIR OREF_VENDORS=1 isole_objet.py PROJET DE A [variante ...]     variante : N (objet seul), N.k.. (un descendant seul), -NOM (sans ce plugin), stems (avec les plugins des stems), nu (sans les plugins du groupe) ; combinables par +
import sys,os,json,types,subprocess; H=os.path.dirname(os.path.abspath(__file__))+"/.."; sys.path.insert(0,H); import reference as ref, numpy as np
from concurrent.futures import ThreadPoolExecutor
S=os.environ["OP_WORK"]; src,t0,t1,*V=sys.argv[1:]; t0,t1=float(t0),float(t1); P=json.load(open(src)); D=os.path.dirname(src)
def every(o):
    if isinstance(o,dict):
        yield o
        for v in o.values(): yield from every(v)
    elif isinstance(o,list):
        for v in o: yield from every(v)
if not V: V=[str(i) for i,x in enumerate(P["items"]) if (x.get("isInfinite") or x["startTime"]<t1 and x["startTime"]+x["duration"]>t0) and not x.get("isMuted") and x["kind"].get("type")!="aux"]
def make(n):
    p=json.loads(json.dumps(P)); w=n.split("+")
    if "stems" not in w:
        for s in p["stems"]:
            for q in every(s["plugins"]): q["isEnabled"]=False
    for v in w:
        if v[0].isdigit():
            i,*r=map(int,v.split(".")); p["items"]=[x for j,x in enumerate(p["items"]) if j==i or x["kind"].get("type")=="aux"]; g=next(x for x in p["items"] if x["id"]==P["items"][i]["id"])
            for k in r: g["kind"]["children"]=[g["kind"]["children"][k]]; g=g["kind"]["children"][0]
        if v=="nu":
            for q in every(g["plugins"]):
                if "isEnabled" in q: q["isEnabled"]=False
        if v[0]=="-":
            for q in every(p):
                if q.get("formatName") and q.get("name","").replace(" ","").startswith(v[1:]): q["isEnabled"]=False
    f=D+"/i_%s.objekat"%n; json.dump(p,open(f,"w")); return f
def lot(a):
    k,vs=a; out=[]
    with ref.App(types.SimpleNamespace(app=S+"/dd-main/Build/Products/Release/objekat.app",work=S+"/ref",tag="P",jobs=1),"i%d"%k) as c:
        for n in vs:
            f=make(n); g=D+"/i2_%s.objekat"%n; c.send("project.open",{"path":f}); c.send("wait_idle"); c.send("project.save_as",{"path":g}); w=f[:-8]+"_T.wav"
            for _ in range(2): j=c.send("export.run",{"path":w,"format":"wav","sample_rate":48000,"bit_depth":24,"dithering":False,"start":0,"end":t1,"background":True}); c.send("job.wait",{"id":j["job_id"],"timeout_ms":200000})
            r=f[:-8]+"_R.wav"; subprocess.run([H+"/../moteur-rust-proto/build/op-proto","render",g,r,"--seconds=%g"%t1,"--block=512","--compat","--amorce"],check=True,capture_output=True)
            x,y=ref.read(w)[0],ref.read(r)[0]; m=min(x.shape[1],y.shape[1]); d=np.abs(x[:,:m]-y[:,:m]).max(0); i=np.flatnonzero(d>1e-5)
            print("%-28s niveau %6.1f écart %6.1f | 1er > -100 dB : %s"%(n,ref.db(np.abs(x).max()),ref.db(d.max()),"%.4f s"%(i[0]/48000) if len(i) else "-"),flush=True)
with ThreadPoolExecutor(3) as ex: list(ex.map(lot,[(k,V[k::3]) for k in range(3) if V[k::3]]))
