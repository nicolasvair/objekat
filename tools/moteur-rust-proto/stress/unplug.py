"""Un disque qui s'en va sous les longs fichiers : éjecté ou arraché, en lecture ou pendant un export ; et un fichier réécrit sur place. unplug.py [cas]
Le disque est une image créée ici, retirée à la fin."""
import sys,os,plistlib,subprocess,wave; sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from lib import *
import numpy as np
W=S+"/w"; os.makedirs(W,exist_ok=True); FR=48000
def tone(p,hz,sec,bits=16,amp=.2):
    t=np.arange(int(sec*FR))/FR; x=amp*np.sin(2*np.pi*hz*t); a=(x*(2**(bits-1)-1)).astype("<i4")
    b=a.astype("<i2").tobytes() if bits==16 else a.view(np.uint8).reshape(-1,4)[:,:3].tobytes()
    with wave.open(p,"wb") as w: w.setnchannels(1); w.setsampwidth(bits//8); w.setframerate(FR); w.writeframes(b)
class Disk:
    def __init__(s,n): s.n=n; s.img=W+"/"+n
    def __enter__(s):
        subprocess.run(["rm","-f",s.img+".dmg"]); subprocess.run(["hdiutil","create","-size","300m","-fs","HFS+","-volname",s.n,s.img],check=True,capture_output=True); s.mount(); return s
    def mount(s):
        d=plistlib.loads(subprocess.run(["hdiutil","attach","-plist",s.img+".dmg"],check=True,capture_output=True).stdout); e=[x for x in d["system-entities"] if "mount-point" in x][0]; s.dev=e["dev-entry"]; s.at=e["mount-point"]
    def eject(s,force=False): return subprocess.run(["hdiutil","detach",s.dev]+(["-force"] if force else []),capture_output=True,text=True).returncode==0
    def __exit__(s,*e): s.eject(True); os.remove(s.img+".dmg")
def project(name,files):
    base=S+"/projects/clip_brut"; D=W+"/unplug_"+name; subprocess.run(["rm","-rf",D]); subprocess.run(["cp","-R",base,D],check=True); p=D+"/clip_brut.objekat"; d=json.load(open(p)); i=next(x for x in d["items"] if x["kind"].get("type")=="clip"); d["items"]=[]
    import uuid
    for k,f in enumerate(files):
        y=json.loads(json.dumps(i)); y.update(id=str(uuid.uuid4()).upper(),startTime=0,duration=100,lane=k,plugins=[],volume=0,fadeIn=0,fadeOut=0); y["kind"].update(filePath=f,sourceOffset=0,fileDuration=100,speedRatio=1); d["items"].append(y)
    json.dump(d,open(p,"w")); return p
def level(q,hz):       # ce qui sort depuis le dernier `reset`, la dernière demi-seconde, à cette hauteur
    f=W+"/unplug.f32"; q("perf.audio_probe",action="dump",path=f); x=np.fromfile(f,"<f4")[::2][-24000:]; return round(float(abs(np.exp(-2j*np.pi*hz*np.arange(len(x))/FR)@x)*2/max(1,len(x))),3)
def play(q,at=0.0): q("perf.audio_probe",action="reset"); q("transport.play",seconds=at)
def removal(force):
    with Disk("OBJSTRESS%d"%force) as k, Run("rust","unplug%d"%force) as q:
        tone(W+"/ici.wav",440,100); tone(k.at+"/la.wav",1000,100); q.open(project("retrait%d"%force,[W+"/ici.wav",k.at+"/la.wav"]))
        play(q); time.sleep(2); a=(level(q,440),level(q,1000)); t=time.time(); ok=k.eject(force); t=time.time()-t; time.sleep(3); b=(level(q,440),level(q,1000)); q("transport.stop")
        k.mount(); time.sleep(4); play(q); time.sleep(2); c=(level(q,440),level(q,1000))
        print("arraché" if force else "éjecté ","en %.1f s, accepté %s | avant %s, sans le disque %s, revenu %s | vivant %s, disque %s"%(t,ok,a,b,c,q.alive(),q.st()["disk"]),flush=True)
def export():
    with Disk("OBJSTRESSX") as k, Run("rust","unplugx") as q:
        fs=[]
        for i in range(8): tone(k.at+"/f%d.wav"%i,300+100*i,100); fs.append(k.at+"/f%d.wav"%i)
        p=project("export",fs); d=json.load(open(p)); q.open(p)
        o=W+"/unplug_out.wav"; j=q("export.run",path=o,format="wav",bit_depth=24,start=0.0,end=100.0); time.sleep(float(os.environ.get("APRES",".15"))); k.eject(True)
        try: r=q("job.wait",id=j["job_id"])
        except ObjekatError as e: r=str(e)
        print("export, disque arraché :",str(r)[:260],"| fichier laissé",os.path.exists(o),"| vivant",q.alive(),flush=True)
def rewrite():
    with Run("rust","unplugr") as q:
        f=W+"/reecrit.wav"; tone(f,440,100); q.open(project("reecrit",[f])); play(q); time.sleep(2); a=level(q,440)
        tone(W+"/neuf.wav",1000,100,24); open(f,"r+b").write(open(W+"/neuf.wav","rb").read()); time.sleep(4); b=(level(q,440),level(q,1000))
        x=np.fromfile(W+"/unplug.f32","<f4"); print("réécrit sur place (16 → 24 bits) : avant %s, après 440/1000 %s, crête %.3f (0,2 voulu)"%(a,b,abs(x).max()),q.st()["disk"],flush=True)
C=dict(ejecte=lambda:removal(0),arrache=lambda:removal(1),export=export,reecrit=rewrite)
for n in sys.argv[1:] or C: C[n]()
