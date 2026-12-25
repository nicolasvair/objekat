"""Projets abîmés ou absurdes, tirés des 68 projets de référence. Graine = reproductible."""
import json,glob,os,random,copy,uuid
P=os.environ["OBJ_STRESS_WORK"]+"/projects/"
FILES=sorted(glob.glob(P+"*/*.objekat")+glob.glob(P+"*/*/*.objekat"))
EXT={ # valeurs que l'app ou un fichier abîmé pourrait porter
 "startTime":[0,-1,-3600,1e-12,3599.9999,1e6,1e9,-1e9],"duration":[0,1e-9,1/48000,.5/48000,1e-4,3600,1e6,1e9,-1],
 "sourceOffset":[0,-5,2.9999,3,3.0001,1e5,1e12,-1e12],"speedRatio":[255.5,256,.00395,1e-6,.001,.01,.1,8,100,1e4,1e9,0,-1],
 "loopRangeStart":[0,-10,-1e6,.5,2.99999,1e6],"loopRangeEnd":[0,1e-9,1/48000,1e-5,.001,3,1e6,-1],
 "volume":[-1e9,-96,40,200,1e9],"pan":[-1,1,-50,50],"fadeIn":[0,-1,1e-9,5,1e9],"fadeOut":[0,-1,1e-9,5,1e9],"amount":[0,-1,1,5,-5,1e9],
 "t":[0,-1e6,-1,1e-12,1e6,1e12],"v":[-1e9,-96,0,1,48,1e9],"c":[-1,1,.999999,-.999999,5,-5],"tempo":[1e-6,.5,1,999,1e6,0,-120],
 "startBeat":[0,-1e6,-1,1e-9,1e6,1e12],"lengthBeats":[0,-1,1e-9,1e-6,1e6,1e12],"pitch":[-1,0,127,128,1000,-1000],"velocity":[0,-1,1,127,128,1000],
 "gainDb":[-1e9,40,1e9],"levelDb":[-1e9,-60,40,1e9],"inputTrimDb":[-1e9,60,1e9],"outputTrimDb":[-1e9,60,1e9],"compensationDb":[-1e9,60,1e9],
 "timeSigDenominator":[0,-4,1,1024],"timeSigNumerator":[0,-4,1000]}
def walk(x,f):
    if isinstance(x,dict):
        f(x)
        for v in list(x.values()): walk(v,f)
    elif isinstance(x,list):
        for v in list(x): walk(v,f)
def items(d):
    out=[]
    def g(l,owner):
        for i in l:
            out.append((l,i))
            if isinstance(i.get("kind"),dict) and i["kind"].get("children"): g(i["kind"]["children"],i)
    g(d["items"],None); return out
def fresh(x):
    m={}
    def f(o):
        for k in ("id",):
            if isinstance(o.get(k),str) and len(o[k])==36: m[o[k]]=str(uuid.uuid4()).upper()
    walk(x,f); s=json.dumps(x)
    for a,b in m.items(): s=s.replace(a,b)
    return json.loads(s)
def mutate(d,r,n):
    done=[]
    for _ in range(n):
        its=items(d); op=r.choice(["num"]*7+["loop","loop","speed","warp","dup","nest","deep","move","send","points","note","expr","rack","side","inf","empty","del"])
        if not its: break
        l,i=r.choice(its); k=i.get("kind",{})
        if op=="num":
            slots=[]; walk(d,lambda o:slots.extend((o,q) for q in o if q in EXT and isinstance(o[q],(int,float)) and not isinstance(o[q],bool)))
            if slots:
                q0=r.choice(sorted({q for _,q in slots})); o,q=r.choice([s for s in slots if s[1]==q0]); o[q]=r.choice(EXT[q]); done.append("%s=%g"%(q,o[q]))
                if q=="pitch" or q=="velocity": o[q]=int(o[q])
        elif op=="loop": i["loopEnabled"]=True; i["loopRangeStart"]=r.choice(EXT["loopRangeStart"]); i["loopRangeEnd"]=i["loopRangeStart"]+r.choice([1e-9,1e-6,1/48000,2/48000,.001,.31,5]); i["duration"]=r.choice([1,5,3600]); done.append("loop %g+%g"%(i["loopRangeStart"],i["loopRangeEnd"]-i["loopRangeStart"]))
        elif op=="speed" and k.get("type")=="clip": k["speedRatio"]=r.choice(EXT["speedRatio"]); k["isReversed"]=r.random()<.5; done.append("speed %g rev %s"%(k["speedRatio"],k["isReversed"]))
        elif op=="warp" and k.get("type")=="clip": i.setdefault("automation",[]).append({"param":{"type":"speed"},"points":[{"t":r.uniform(-1,4),"v":r.choice([-48,48,0,1e6,-1e6,12]),"c":r.choice([-1,1,0,.99,-.7])} for _ in range(r.choice([1,2,3,400]))]}); done.append("warp")
        elif op=="dup": l.append(fresh(copy.deepcopy(i)) if r.random()<.7 else copy.deepcopy(i)); done.append("dup")
        elif op=="nest" and i in l: l.remove(i); l.append({"id":str(uuid.uuid4()).upper(),"startTime":i.get("startTime",0),"duration":r.choice([i.get("duration",1),0,.2,50]),"lane":0,"volume":0,"pan":0,"fadeIn":0,"fadeOut":0,"isMuted":False,"stemID":i.get("stemID"),"plugins":[],"loopEnabled":r.random()<.5,"loopRangeStart":0,"loopRangeEnd":r.choice([.01,.5,2]),"kind":{"type":"group","children":[i],"isExpanded":False}}); done.append("nest")
        elif op=="deep" and i in l:
            l.remove(i); x=i; N=r.choice([5,20,60])
            for _ in range(N): x={"id":str(uuid.uuid4()).upper(),"startTime":x.get("startTime",0),"duration":x.get("duration",1),"lane":0,"volume":0,"pan":0,"fadeIn":0,"fadeOut":.1,"isMuted":False,"stemID":i.get("stemID"),"plugins":[],"kind":{"type":"group","children":[x],"isExpanded":False}}
            l.append(x); done.append("deep%d"%N)
        elif op=="move":
            g=[x for _,x in its if x.get("kind",{}).get("type")=="group" and x is not i]
            if g and i in l:
                t=r.choice(g); ins=[]; 
                if isinstance(k.get("children"),list): walk(i,lambda o:ins.append(id(o)))
                if id(t) not in ins: l.remove(i); t["kind"].setdefault("children",[]).append(i); done.append("move")
        elif op=="send":
            ids=[x["id"] for _,x in its]+[s["id"] for s in d["stems"]]; i.setdefault("sends",[]).append({"auxID":r.choice(ids),"levelDb":r.choice([0,-6,40]),"enabled":True,"tap":r.choice(["input","preFader","postFader"])}); done.append("send")
        elif op=="points":
            o=[]; walk(d,lambda q:o.append(q) if isinstance(q.get("points"),list) and q["points"] and isinstance(q["points"][0],dict) else None)
            if o:
                q=r.choice(o); z=r.choice(["same","many","none","back"])
                if z=="none": q["points"]=[]
                elif z=="same":
                    for p in q["points"]: p["t"]=.5
                elif z=="back": q["points"].reverse()
                else: q["points"]=[{"t":j*1e-4,"v":r.uniform(-60,6),"c":r.uniform(-1,1)} for j in range(20000)]
                done.append("points "+z)
        elif op=="note" and k.get("type")=="midiClip": k["notes"]=[{"id":str(uuid.uuid4()).upper(),"startBeat":r.uniform(0,.01) if r.random()<.5 else r.uniform(-1,8),"lengthBeats":r.choice([1e-6,.01,1,1e6]),"pitch":r.randint(0,127),"velocity":r.randint(1,127)} for _ in range(r.choice([0,1,300,8000]))]; done.append("notes %d"%len(k["notes"]))
        elif op=="expr" and k.get("type")=="midiClip": i["midiExpressions"]=[{"kind":r.choice(["bend","pressure","cc1","cc64","cc999","poly60","poly","zz","cc-3"]),"points":[r.choice([r.uniform(-2,8),1e9,0]) if j%2==0 else r.choice([0,9000,-5,1<<20]) for j in range(r.choice([1,2,7,4000]))]} for _ in range(3)]; done.append("expr")
        elif op=="rack":
            pl=i.setdefault("plugins",[]); v=[fresh(copy.deepcopy(pl))[:3] if r.random()<.4 else [] for _ in range(r.choice([0,1,3,40]))]; pl.append({"id":str(uuid.uuid4()).upper(),"identifier":"","formatName":"","isEnabled":True,"name":"//","rack":{"voices":v,"wetDb":[0]*r.choice([0,1,len(v)]),"voiceMutes":[]}}); done.append("rack%d"%len(v))
        elif op=="side":
            pl=[]; walk(d,lambda o:pl.append(o) if o.get("identifier") in("compressor",) else None); ids=[x["id"] for _,x in its]+[s["id"] for s in d["stems"]]+["absent"]
            if pl: r.choice(pl)["sidechain"]={"sourceID":r.choice(ids)}; done.append("side")
        elif op=="inf": i["isInfinite"]=True; done.append("infini")
        elif op=="empty" and k.get("type")=="group": k["children"]=[]; done.append("vide")
        elif op=="del" and i in l: l.remove(i); done.append("del")
    return done
def load(f):
    d=json.load(open(f))
    def fix(o):
        if isinstance(o.get("filePath"),str) and not o["filePath"].startswith("/"): o["filePath"]=os.path.dirname(f)+"/"+o["filePath"]
    walk(d,fix); return d
