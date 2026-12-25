import sys,os,copy,json,uuid,subprocess,time,shutil,resource; sys.path.insert(0,os.path.dirname(os.path.abspath(__file__))); import mut
os.makedirs(os.environ["OBJ_STRESS_WORK"]+"/w",exist_ok=True)
from concurrent.futures import ThreadPoolExecutor
S=os.environ["OBJ_STRESS_WORK"]; EXE=sys.argv[1]; U=lambda:str(uuid.uuid4()).upper()
P=lambda n:next(f for f in mut.FILES if f.endswith("/%s.objekat"%n))
base=mut.load(P("clip_brut")); tone=next(i for _,i in mut.items(base) if "tone" in i["kind"].get("filePath","")); src=tone["kind"]["filePath"]
comp=[]; mut.walk(mut.load(P("chaine")),lambda o:comp.append(o) if o.get("identifier")=="compressor" else None)
def clip(k,fx=0,**q):
    i=copy.deepcopy(tone); i.update(id=U(),lane=k,startTime=0,duration=2.0,volume=-40,plugins=[dict(comp[0],id=U()) for _ in range(fx)]); i.update(q); return i
def grp(ch): g=clip(0); g["kind"]={"type":"group","children":ch,"isExpanded":False}; return g
def deep(n):
    x=clip(0)
    for _ in range(n): x=grp([x])
    return [x]
C={"clips_20000":lambda:[clip(k) for k in range(20000)],"clips_70000":lambda:[clip(k) for k in range(70000)],"profond_300":lambda:deep(300),"profond_490":lambda:deep(490),"chaine_2000":lambda:[clip(0,2000)],"groupe_5000":lambda:[grp([clip(k) for k in range(5000)])],
 "bloc_1":1,"bloc_7":7,"bloc_4096":4096,"bloc_8192":8192,"bloc_16384":16384,"sr_8000":("sr",8000),"sr_384000":("sr",384000),"sr_1":("sr",1),"tout_vide":lambda:[]}
def run(n):
    v=C[n]; f=S+"/w/gros_%s.objekat"%n; blk,sr=512,48000; sys.setrecursionlimit(9000)
    if callable(v): d=copy.deepcopy(base); d["items"]=v(); json.dump(d,open(f,"w"))
    else:
        d=copy.deepcopy(base); json.dump(d,open(f,"w"))
        if isinstance(v,tuple): sr=v[1]
        else: blk=v
    # l'édition fait passer par la bascule entre deux graphes
    cmd=[EXE,"session",f,"--device=offline","--sr=%d"%sr,"--block=%d"%blk,"--session-block=%d"%max(512,blk),"--input=silence","--seconds=0.4","--script=0 play 0; 4096 edit "+f,"--out=/dev/null"]; t=time.time()
    try: r=subprocess.run(cmd,capture_output=True,text=True,timeout=100); e=[l for l in r.stderr.splitlines() if "panicked" in l or "ERROR" in l or "assert" in l or "cycle" in l]; k=r.stderr.splitlines(); res="code %d %s"%(r.returncode,(e+k)[:3] if r.returncode else "")
    except subprocess.TimeoutExpired: res="*** plus de 100 s ***"
    if "clips" in n or "groupe" in n: os.remove(f)
    return "%-14s %5.1f s %s"%(n,time.time()-t,res[:400])
with ThreadPoolExecutor(5) as ex:
    for l in ex.map(run,sys.argv[2:] or C): print(l,flush=True)
