"""Fichiers son abîmés, extrêmes ou malades, joués et exportés par l'app. media.py MOTEUR [cas ...]"""
import sys; sys.path.insert(0,__import__("os").path.dirname(__import__("os").path.abspath(__file__)))
from lib import *
import struct,shutil,copy,uuid,numpy as np; import mut
from concurrent.futures import ThreadPoolExecutor
def wav(data,ch=1,sr=48000,bits=16,fmt=1,size=None,riff=None):
    al=ch*bits//8; n=len(data) if size is None else size
    return b"RIFF"+struct.pack("<I",(riff if riff is not None else 36+n)&0xffffffff)+b"WAVEfmt "+struct.pack("<IHHIIHH",16,fmt,ch,sr&0xffffffff,(sr*al)&0xffffffff,al&0xffff,bits)+b"data"+struct.pack("<I",n&0xffffffff)+data
s=(np.sin(np.arange(48000)*.06)*9000).astype("<i2").tobytes(); f=(np.sin(np.arange(48000)*.06)*.3).astype("<f4")
def nan(v): g=f.copy(); g[5000:5010]=v; return wav(g.tobytes(),1,48000,32,3)
C={"vide":b"","entete_seul":wav(b""),"un_echantillon":wav(b"\x00\x20"),"tronque":wav(s[:4000],size=len(s)*50),"ment_4go":wav(s,size=0xfffffff0),"nan":nan(np.nan),"inf":nan(np.inf),"enorme_1e30":nan(1e30),
 "8bits_8k":wav(bytes(range(256))*200,1,8000,8),"64canaux":wav(np.tile(np.frombuffer(s,"<i2")[:4800,None],(1,64)).tobytes(),64),"sr_1hz":wav(s[:200],sr=1),"sr_0":wav(s,sr=0),"sr_2e9":wav(s,sr=2000000000),"texte":b"ceci n'est pas un son\n"*400,"zero_canal":wav(s,ch=0),"bits_7":wav(s,bits=7),
 "mp3_casse":b"ID3\x04\0\0\0\0\0\x0a"+os.urandom(30000),"flac_casse":b"fLaC\0\0\0\x22"+os.urandom(30000),"ogg_casse":b"OggS"+os.urandom(30000),"aiff_casse":b"FORM\0\0\x40\0AIFFCOMM\0\0\0\x12"+os.urandom(9000)}
def rf64(p):   # 3 milliards d'images, 8 bits mono, creux sur le disque
    n=3_000_000_000
    with open(p,"wb") as h: h.write(b"RF64\xff\xff\xff\xffWAVEds64"+struct.pack("<IQQQI",28,n+72,n,n,0)+b"fmt "+struct.pack("<IHHIIHH",16,1,1,48000,48000,1,8)+b"data\xff\xff\xff\xff"+b"\x90"*48000); h.truncate(n+80)
eng=sys.argv[1]; names=sys.argv[2:] or list(C)+["geant","dossier","interdit","absent"]
base=mut.load(next(f for f in mut.FILES if f.endswith("/chaine.objekat")))
def run(n):
    D="/tmp/med_%s_%s"%(eng,n); shutil.rmtree(D,ignore_errors=True); os.makedirs(D+"/samples"); p=D+"/samples/x.wav"
    if n=="geant": rf64(p)
    elif n=="dossier": os.mkdir(p)
    elif n=="absent": pass
    else: open(p,"wb").write(C.get(n,wav(s)))
    if n=="interdit": os.chmod(p,0)
    d=copy.deepcopy(base); i=[x for _,x in mut.items(d)][0]; ok=copy.deepcopy(i); ok["id"]=str(uuid.uuid4()).upper(); ok["plugins"]=[]; ok["startTime"]=1.0; ok["lane"]=3; ok["volume"]=-12
    for q in i["plugins"]: pass
    i["kind"]["filePath"]="samples/x.wav"; d["items"]=[i,ok]; shutil.copy(ok["kind"]["filePath"],D+"/samples/bon.wav"); ok["kind"]["filePath"]="samples/bon.wav"; json.dump(d,open(D+"/x.objekat","w")); res="?"
    try:
        with Run(eng,"m%s%s"%(eng[0],n)) as r:
            try:
                r.open(D+"/x.objekat"); r("perf.audio_probe",action="reset"); r("transport.play",seconds=0.0); time.sleep(1.8); r("transport.stop"); live=""
                if eng=="rust":
                    r("perf.audio_probe",action="dump",path=D+"/l.f32"); x=np.fromfile(D+"/l.f32","<f4"); live="lecture %s fin %.4f"%("ok" if np.isfinite(x).all() else "NaN %d"%(~np.isfinite(x)).sum(),np.sqrt(np.mean(np.nan_to_num(x[-48000:],nan=0,posinf=0,neginf=0)**2)))
                j=r("export.run",path=D+"/e.wav",format="wav",bit_depth=24,start=0,end=3); q=r("job.wait",id=j["job_id"]); b=open(D+"/e.wav","rb").read(); k=b.find(b"data"); y=(lambda a:(a[:,0]|(a[:,1].astype("i4")<<8)|(a[:,2].astype("i1").astype("i4")<<16))/8388608.)(np.frombuffer(b[k+8:k+8+(len(b)-k-8)//3*3],"u1").reshape(-1,3).astype("i4")); fin=np.isfinite(y)
                r("object.split_at",id=i["id"],time=.5) if 0 else None
                res="%s | export %s fin %.4f mem %.0f Mo"%(live,"ok" if fin.all() else "NaN %d"%(~fin).sum(),np.sqrt(np.mean(np.where(fin,y,0)[-96000:]**2)),ru(r.pid)["foot"])
            except Exception as e: res="ERREUR "+repr(e)[:150]
            if not r.alive(): res="*** MORT code %s ***"%r.a.p.returncode+" "+res
    except Exception as e: res="ERREUR "+repr(e)[:200]
    if n=="interdit": os.chmod(p,0o644)
    shutil.rmtree(D,ignore_errors=True); return n,res
with ThreadPoolExecutor(3) as ex:
    for n,x in ex.map(run,names): print("%-15s %s"%(n,x),flush=True)
