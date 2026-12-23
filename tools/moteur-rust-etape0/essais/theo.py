import sys,json,wave,subprocess,types,copy,os; sys.path[:0]=['../moteur-rust-etape0','../../tools']; import reference as R, numpy as np
S=sys.argv[1]; o=types.SimpleNamespace(app=S+'/dd/Build/Products/Release/objekat.app'); D=S+'/ref/projects/vitesses'; d=json.load(open(D+'/vitesses.objekat')); f=D+'/un.objekat'
with R.App(o,'th') as c:
    for i in d['items'][:4]:
        k=i['kind']; w=wave.open(D+'/'+k['filePath'] if not k['filePath'].startswith('/') else k['filePath']); sr=w.getframerate(); s=np.frombuffer(w.readframes(w.getnframes()),'<i2').reshape(-1,2)[:,1]/32768
        json.dump(dict(d,items=[i]),open(f,'w')); c.send("project.open",{"path":f}); c.send("wait_idle"); out=f'{S}/live/bis/va.wav'
        j=c.send("export.run",{"path":out,"format":"wav","sample_rate":48000,"bit_depth":24,"dithering":False,"start":0,"end":4,"background":True}); c.send("job.wait",{"id":j["job_id"],"timeout_ms":60000})
        subprocess.run(['build/op-proto','render',f,f'{S}/live/bis/vr.wav','--seconds=4','--block=512'],capture_output=True)
        t0=int((i['startTime']+.3)*48000); n=np.arange(t0,t0+4000); x=(n/48000-i['startTime'])*k['speedRatio']*sr; q=np.floor(x).astype(int)[:,None]+np.arange(-400,401); u=x[:,None]-q; ref=(s[q]*np.sinc(u)*np.cos(np.pi*u/803)**2).sum(1)
        for m,p in(('Tracktion',out),('Rust',f'{S}/live/bis/vr.wav')):
            y=R.read(p)[0][1,t0:t0+4000]; dr=np.gradient(ref); A=np.stack([ref,-dr],1); g,b=np.linalg.lstsq(A,y,rcond=None)[0]; r=y-A@[g,b]; print('vitesse %.4f %s  départ %.2f éch. %-10s en retard de %+.3f éch., résidu %.1f dBFS'%(k['speedRatio'],sr,i['startTime']*48000,m,b/g,R.db(np.abs(r).max())))
os.remove(f)
