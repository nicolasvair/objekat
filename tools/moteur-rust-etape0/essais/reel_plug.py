# vrais projets AVEC tous leurs plugins (copies) : l'app deux fois, le prototype deux fois, et l'écart par demi-seconde.
#   OP_WORK=DIR OREF_VENDORS=1 reel_plug.py NOM PROJET FIN [fixe] [extra=--isole=2]   fixe : sans les plugins au hasard interne ni ceux qui diffèrent seuls (plugins.py)
import os,time; os.environ.setdefault("OREF_AUDIO","--virtual-audio=out:2,sr:48000,bs:512")      # sans sortie audio, des plugins perdent leur état
import json,os,sys,types,subprocess,time
H=os.path.dirname(os.path.abspath(__file__))+"/.."; sys.path.insert(0,H); import reference as ref, numpy as np
S=os.environ["OP_WORK"]; n,src,end,*opt=sys.argv[1:]; end=float(end); fixe="fixe" in opt; extra=[x[6:] for x in opt if x.startswith("extra=")]; D=S+"/reelp/"+n; os.makedirs(D,exist_ok=True); home=os.path.dirname(src)
HASARD=("ValhallaDelay","ValhallaFutureVerb","ValhallaVintageVerb","Magic7","UADx Anthem Synth","ValhallaSpaceModulator","UADx Opal","Pure LoFi","UADx PolyMAX","MiniBrute","Pro-R","One","Prophet","UADx Studio D","Ghz Lossy","Devil-Loc","CMI V","Modular V","Melodyne")
p=json.load(open(src)); c={"plugins":0,"actifs":0,"sortes":set(),"retirés":0,"absents":0}
def walk(o,branche=False):
    if isinstance(o,dict):
        branche=branche or "rack" in o or "voices" in o
        if branche:      # l'export de l'app perd les trims d'un plugin en branche parallèle : retirés des deux côtés
            for k in ("inputTrimDb","outputTrimDb","compensationDb"):
                if o.pop(k,0): c["trims"]=c.get("trims",0)+1
        if o.get("formatName") in ("AudioUnit","VST3") and "identifier" in o:
            if fixe and o["name"].startswith(HASARD): o["isEnabled"]=False; c["retirés"]+=1
            c["plugins"]+=1; c["actifs"]+=o.get("isEnabled",True); c["sortes"].add(o["name"])
        f=o.get("filePath")
        if isinstance(f,str) and not os.path.isabs(f):
            q=D+"/"+f; os.makedirs(os.path.dirname(q),exist_ok=True)
            if os.path.exists(home+"/"+f): os.path.exists(q) or subprocess.run(["cp","-c",home+"/"+f,q])
            else: c["absents"]+=1
        for v in o.values(): walk(v,branche)
    elif isinstance(o,list):
        for v in o: walk(v,branche)
walk(p); t="f" if fixe else "t"; a,b=D+"/avant_%s.objekat"%t,D+"/%s_%s.objekat"%(n,t); json.dump(p,open(a,"w")); T=[D+"/%s_T%d.wav"%(t,k) for k in (1,2)]; R=[D+"/%s_R%d.wav"%(t,k) for k in (1,2)]
t0=time.time()
if not all(map(os.path.exists,T+[b])):
    for f in T+[b]:
        if os.path.exists(f): os.remove(f)
    with ref.App(types.SimpleNamespace(app=S+"/dd-main/Build/Products/Release/objekat.app",work=S+"/ref",tag="P",jobs=1),"P"+n+t) as k:
        k.send("project.open",{"path":a}); k.send("wait_idle"); time.sleep(3); k.send("project.save_as",{"path":b})
        # Le premier export d'une session réapplique l'état des plugins, et Pro-Q 4 en change de son : on le jette.
        for f in [D+"/%s_T0.wav"%t]+T: j=k.send("export.run",{"path":f,"format":"wav","sample_rate":48000,"bit_depth":24,"dithering":False,"start":0,"end":end,"background":True}); k.send("job.wait",{"id":j["job_id"],"timeout_ms":280000})
t1=time.time()
for k,f in enumerate(R):
    q=subprocess.run([H+"/../moteur-rust-proto/build/op-proto","render",b,f,"--seconds=%g"%end,"--block=512","--compat","--amorce",*(extra if k else [])],capture_output=True,text=True)
    if q.returncode: print(n,"ÉCHEC",q.returncode,q.stderr[-600:]); sys.exit(1)
x=[ref.read(f)[0] for f in T+R]; m=min(y.shape[1] for y in x); x=[y[:,:m] for y in x]; g=lambda i,j: ref.db(np.abs(x[i]-x[j]).max())
print(n,t,{k:len(v) if isinstance(v,set) else v for k,v in c.items()},"app %.0f s"%(t1-t0),"rust %.0f s"%((time.time()-t1)/2),q.stdout.strip()[:300])
print("  niveau %.1f  T/T %.1f  R/R %.1f  T1/R %.1f  T2/R %.1f"%(ref.db(np.abs(x[0]).max()),g(0,1),g(2,3),g(0,2),g(1,2)))
W=24000; f=lambda i,j:[round(max(ref.db(np.abs(x[i][:,s:s+W]-x[j][:,s:s+W]).max()),-200)) for s in range(0,m-W+1,W)]
z=ref.read(D+"/%s_T0.wav"%t)[0] if os.path.exists(D+"/%s_T0.wav"%t) else None
if z is not None: print("  premier export contre le deuxième %.1f"%ref.db(np.abs(z[:,:m]-x[0][:,:m]).max()))
print("  T2/R par 0,5 s",f(1,2)); print("  T/T",f(0,1))
