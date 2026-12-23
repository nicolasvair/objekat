# une sinusoïde sous une courbe de vitesse, comparée à sin(2πf·W(t)) : le moteur Rust, puis l'app.  OP_WORK=DIR ./vitesse_theo.py
import json,os,subprocess,sys,wave,types; H=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,H+"/.."); import numpy as np, reference as ref
S=os.environ["OP_WORK"]; D=S+"/ref/projects/vitesse_theo"; os.makedirs(D+"/samples",exist_ok=True); F=700.; N=48000*6
with wave.open(D+"/samples/sinus.wav","wb") as w:
    w.setnchannels(1); w.setsampwidth(3); w.setframerate(48000); x=np.round(.5*np.sin(2*np.pi*F*np.arange(N)/48000)*2**23).astype("<i4"); w.writeframes(x.view(np.uint8).reshape(-1,4)[:,:3].tobytes())
p=json.load(open(S+"/ref/projects/courbe_vitesse/courbe_vitesse.objekat")); i=p["items"][0]; i["kind"].update(filePath="samples/sinus.wav",fileDuration=6,sourceOffset=1); i["duration"]=2.5; i["fadeIn"]=i["fadeOut"]=0
P=[(0,0,0),(1,12,.5),(2,-5,0)]; next(a for a in i["automation"] if a["param"]["type"]=="speed")["points"]=[dict(t=t,v=v,c=c) for t,v,c in P]; q=D+"/vitesse_theo.objekat"; json.dump(p,open(q,"w"))
kt,kv=[],[]
for (a,u,c),(b,v,_) in zip(P,P[1:]):
    for k in range(32 if c else 1): z=k/32; kt.append(a+z*(b-a)); kv.append(u+(v-u)*(z*(1-c)/(1+c-2*c*z)))
kt.append(P[-1][0]); kv.append(P[-1][1]); M=64; t=np.arange(0,120000*M+1)/(48000*M); r=2**(np.interp(t,kt,kv)/12); W=np.concatenate([[0],np.cumsum((r[1:]+r[:-1])/2)/(48000*M)])[::M][:120000]
want=.5*np.sin(2*np.pi*F*(1+W)); gain=None
def judge(n,y):
    g=float(y[2000:118000]@want[2000:118000]/(want[2000:118000]@want[2000:118000])); e=np.abs(y/g-want)[64:119900]; print(n,"gain %.4f, écart max %.1f dBFS"%(g,ref.db(e.max())))
subprocess.run([H+"/../../moteur-rust-proto/build/op-proto","render",q,D+"/r.f32","--seconds=3","--block=512"],check=True,stdout=subprocess.DEVNULL); judge("Rust",np.fromfile(D+"/r.f32","<f4")[::2][:120000].astype(float))
o=types.SimpleNamespace(app=S+"/dd-main/Build/Products/Release/objekat.app",work=S+"/ref",tag="T",jobs=1); out=D+"/t.wav"
if os.path.exists(out): os.remove(out)
with ref.App(o,"Ttheo") as c:
    c.send("project.open",{"path":q}); c.send("wait_idle"); j=c.send("export.run",{"path":out,"format":"wav","sample_rate":48000,"bit_depth":24,"dithering":False,"start":0,"end":3,"background":True}); c.send("job.wait",{"id":j["job_id"],"timeout_ms":60000})
y=ref.read(out)[0][0][:120000]; judge("Tracktion",y)
def phase(x): X=np.fft.fft(x); X[len(x)//2:]=0; return np.unwrap(np.angle(np.fft.ifft(X)))      # le retard se lit sur la phase, sans ambiguïté si la sinusoïde part juste
d=(phase(want)-phase(y))/(2*np.pi*F)*48000; d-=2*np.pi*0; k=round(d[3000]/(48000/F)); d-=k*48000/F
print("  retard en échantillons de source :",{round(a/48000,2):round(float(d[a:a+512].mean()),1) for a in range(3000,117000,12000)})
