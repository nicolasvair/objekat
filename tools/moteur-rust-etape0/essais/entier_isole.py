# Un vrai projet (une COPIE), hors ligne : deux fois ici, une fois isolé, plugins aléatoires éteints.   M=DIR essais/entier_isole.py PROJET DÉBUT_S SECONDES   (depuis moteur-rust-proto/)
import json,os,sys,subprocess,numpy as np
from concurrent.futures import ThreadPoolExecutor
f,t,secs=sys.argv[1],int(sys.argv[2]),sys.argv[3]; M=os.environ["M"]; ALEA=("ValhallaDelay","FutureVerb","VintageVerb","Magic7","Pro-R","Opal","Anthem","PolyMAX","Prophet","MiniBrute","Pure LoFi","SpaceModulator","CMI"); n=[0]
def w(x):
    if isinstance(x,dict):
        if x.get("formatName") in("AudioUnit","VST3") and any(k in x["name"] for k in ALEA): x["isEnabled"]=False; n[0]+=1
        for y in x.values(): w(y)
    elif isinstance(x,list): [w(y) for y in x]
p=json.load(open(f)); w(p); g=os.path.join(os.path.dirname(f),"_det_%d.objekat"%os.getpid()); json.dump(p,open(g,"w"))
def go(a):
    o=M+"/ent_%d_%s.f32"%(os.getpid(),a[0]); r=subprocess.run(["build/op-proto","session",g,"--script=0 play %d"%(t*48000),"--seconds="+secs,"--out="+o]+a[1],capture_output=True,text=True); assert r.returncode==0,r.stderr[-400:]
    j=json.loads(r.stdout[r.stdout.index('{"live'):]); y=np.fromfile(o,"<f4"); os.remove(o); return j,y,[l for l in r.stderr.split("\n") if "absent" in l]
with ThreadPoolExecutor(2) as e: R=list(e.map(go,[("a",[]),("b",[]),("i",["--isole=4"])]))
os.remove(g); db=lambda x:round(float(20*np.log10(max(np.abs(x).max(),1e-12))),1)
print(os.path.basename(f),"t=%d"%t,R[0][0]["plugins"],"plugins, éteints",n[0],"| niveau",db(R[0][1]),"| ici/ici",db(R[0][1]-R[1][1]),"| ici/isolé",db(R[0][1]-R[2][1]),"| absents",R[2][2],"| muets",sum(R[2][0]["silent_calls"]))
