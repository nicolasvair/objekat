import sys,types,json,subprocess,time; sys.path[:0]=['../moteur-rust-etape0','../../tools']
import reference as R, numpy as np
S=sys.argv[1]; o=types.SimpleNamespace(app=S+'/dd/Build/Products/Release/objekat.app'); f=S+'/live/projetA/projetA.objekat'; out={}
with R.App(o,'fu') as c:
    c.send("project.open",{"path":f}); c.send("wait_idle")
    for t0 in(0,1.6):
        out[t0]=f'{S}/live/F{t0}.wav'; t=time.time(); j=c.send("export.run",{"path":out[t0],"format":"wav","sample_rate":48000,"bit_depth":24,"dithering":False,"start":t0,"end":118,"background":True}); c.send("job.wait",{"id":j["job_id"],"timeout_ms":100000}); print('Tracktion depuis',t0,'%.1f s'%(time.time()-t))
t=time.time(); p=subprocess.run(['build/op-proto','render',f,S+'/live/FR.wav','--seconds=118','--compat'],capture_output=True,text=True); print('Rust %.1f s'%(time.time()-t),p.stdout[-60:].strip())
A,B,X=R.read(out[0])[0],R.read(out[1.6])[0],R.read(S+'/live/FR.wav')[0]
def show(n,a,b):
    e=np.abs(a-b).max(0)[2048:]; k=np.where(e>1e-5)[0]+2048; g=np.split(k,np.where(np.diff(k)>2000)[0]+1) if len(k) else []; print(n,'max %.1f dBFS'%R.db(e.max()+1e-12),'éch. >-100 dB : %d sur %d'%(len(k),a.shape[1]),[(round(x[0]/48000,3),len(x),round(R.db(np.abs(a-b)[:,x].max()),1)) for x in g][:14],len(g))
show('Rust / Tracktion',A,X); show('Tracktion depuis 0 / depuis 1,6 s',A[:,76800:],B[:,:A.shape[1]-76800])
