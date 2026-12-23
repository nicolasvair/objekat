# Chaque plugin des vrais projets, avec un état réel, dans les deux moteurs, deux fois chacun : déterministe ? même son ?
#   OP_WORK=DIR ./essais/plugins.py list projets.txt      relève les plugins → DIR/plug/list.json (les projets sont LUS, jamais ouverts)
#   again : comme run, en gardant les rendus de Tracktion déjà faits
#   OP_WORK=DIR ./essais/plugins.py run [i/n] [nom ...]   rend et compare → DIR/plug/i.json      (table : relit tout)
import json,os,sys,types,subprocess,re,uuid,collections,time
H=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,H+"/.."); import reference as ref, numpy as np
W=os.environ["OP_WORK"]; D=os.environ.get("OP_PLUG",W+"/plug"); BIN=os.environ.get("OP_BUILD",H+"/../../moteur-rust-proto/build")+"/op-proto"; os.makedirs(D,exist_ok=True)
cmd,*arg=sys.argv[1:]; db=ref.db
# Sans sortie audio, l'app ne prépare pas ses plugins et certains perdent leur état (ValhallaDelay, Devil-Loc) : sa carte virtuelle, muette, suffit.
os.environ.setdefault("OREF_AUDIO","--virtual-audio=out:2,sr:48000,bs:512")
if cmd=="list":
    best={}; n=collections.Counter()
    for f in dict.fromkeys(re.sub(r":\d+$","",l.strip()) for l in open(arg[0]) if l.strip()):
        if "/fixtures/" in f or not os.path.exists(f): continue
        def w(x):
            if isinstance(x,dict):
                if x.get("formatName") in ("AudioUnit","VST3"):
                    k=x["formatName"]+" "+x["name"]; n[k]+=1
                    if x.get("isEnabled",True) and len(str(x.get("stateXML") or ""))>len(str(best.get(k,{}).get("stateXML") or "")): best[k]=x
                for y in x.values(): w(y)
            elif isinstance(x,list): [w(y) for y in x]
        w(json.load(open(f)))
    out=[dict(key=k,count=n[k],plugin=dict(best[k],id=str(uuid.uuid4()).upper())) for k,_ in n.most_common() if k in best]
    json.dump(out,open(D+"/list.json","w")); print(len(out),"plugins, sans état :",[k for k in n if k not in best]); sys.exit()
L=json.load(open(D+"/list.json"))
if cmd=="table":
    for i,x in enumerate(L):
        f=D+"/%d.json"%i; r=json.load(open(f)) if os.path.exists(f) else {"note":"pas fait"}
        print("%4d× %-36s %s"%(x["count"],x["key"][:36],r.get("note") or "T/T %7.1f  R/R %7.1f  T/R %7.1f (à niveau %.1f, gain %+.3f dB, lat %s) %s"%tuple(r[k] for k in ("tt","rr","tr","level","gain","lat","verdict"))))
    sys.exit()
part,*names=arg or ["0/1"]; a,b=map(int,part.split("/")); o=types.SimpleNamespace(app=W+"/dd-main/Build/Products/Release/objekat.app",work=W+"/ref",tag="P",jobs=1)
def cut(r,x): k=min(r.shape[1],x.shape[1]); return r[:,:k],x[:,:k]
def gap(r,x): r,x=cut(r,x); return max(db(np.abs(r-x).max()),-200.)
for i,x in enumerate(L):
    if i%b!=a or (names and not any(n in x["key"] for n in names)): continue
    q=x["plugin"]; synth="Synths" in q["identifier"] or "aumu" in q["identifier"]; r={}; t=time.time()
    src=W+"/ref/projects/"+("midi/midi" if synth else "clip_brut/clip_brut")+".objekat"; p=json.load(open(src)); q.pop("sidechain",None)
    if synth: p["items"][0]["instruments"]=[q]
    else:
        for it in p["items"][1:]: it["startTime"]+=0
        p["stems"][-1 if p["stems"][-1]["name"]=="Main" else 0]["plugins"]=[q]
    f=os.path.dirname(src)+"/_plug_%d_%d.objekat"%(os.getpid(),i); json.dump(p,open(f,"w")); w=[D+"/%d_%s.wav"%(i,k) for k in ("T1","T2","R1","R2")]
    try:
        keep=cmd=="again" and all(map(os.path.exists,w[:2]))
        for v in w[2*keep:]:
            if os.path.exists(v): os.remove(v)
        if not keep: 
         with ref.App(o,"P%d"%i) as c:
            c.send("project.open",{"path":f}); c.send("wait_idle"); time.sleep(1.5)
            for v in w[:2]:
                j=c.send("export.run",{"path":v,"format":"wav","sample_rate":48000,"bit_depth":24,"dithering":False,"start":0,"end":5,"background":True}); c.send("job.wait",{"id":j["job_id"],"timeout_ms":120000})
        for v in w[2:]:
            s=subprocess.run([BIN,"render",f,v,"--seconds=5","--block=512","--compat","--amorce"],capture_output=True,text=True,timeout=120)
            if s.returncode: raise RuntimeError("prototype : %s %s"%(s.returncode,s.stderr[-160:]))
        T1,T2,R1,R2=(ref.read(v)[0] for v in w); n=min(y.shape[1] for y in (T1,T2,R1,R2)); g=ref.diff(T1[:,:n],R1[:,:n])
        r=dict(tt=gap(T1,T2),rr=gap(R1,R2),tr=min(gap(T1,R1),gap(T2,R1)),first=gap(T1,R1),level=db(np.abs(T1).max()),gain=g.get("gain_db",0.),lat=g.get("lag",0))
        r["verdict"]="même son" if r["tr"]<=-100 else "aléatoire, dans son propre écart" if r["tt"]>-120 and r["tr"]<=r["tt"]+3 else "DIFFÉRENT"
    except Exception as e: r={"note":"ÉCHEC "+str(e)[:300]}
    os.remove(f); json.dump(r,open(D+"/%d.json"%i,"w")); print("%.0f s"%(time.time()-t),x["key"],r,flush=True)
