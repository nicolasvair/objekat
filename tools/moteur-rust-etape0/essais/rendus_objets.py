# rendus d'objets : un moteur contre l'autre. objs.py APP S NOM…
import sys,os,json,shutil,glob,argparse,time
from concurrent.futures import ThreadPoolExecutor
W='/Users/nicolasvair/Documents/Xcode/Objekat/objekat-moteur-rust/tools/moteur-rust-etape0'; sys.path.insert(0,W)
import numpy as np
os.environ.setdefault('OREF_AUDIO','--virtual-audio=sr:48000,bs:256')
import reference as R, struct
def rd(p):
    b=open(p,'rb').read(); i=12; f=None
    while i<len(b)-8:
        k,z=b[i:i+4],struct.unpack('<I',b[i+4:i+8])[0]
        if k==b'fmt ': f=struct.unpack('<HHIIHH',b[i+8:i+24])
        if k==b'data': d=b[i+8:i+8+z]; break
        i+=8+z+(z&1)
    ch,sr,bits=f[1],f[2],f[5]
    x=np.frombuffer(d,'<f4').astype(float) if bits==32 else None
    if x is None: return R.read(p)
    return x.reshape(-1,ch).T,sr
app,S=sys.argv[1:3]; names=sys.argv[3:]
def side(n,eng):
    d=S+'/objs/%s-%s'%(n,eng); shutil.rmtree(d,ignore_errors=True); shutil.copytree(S+'/M/projects/'+n,d); src=d+'/'+n+'.objekat'
    o=argparse.Namespace(app=app,work=S+'/objs',tag=eng,jobs=1); out={}; c0=None
    class A(R.App): pass
    os.environ.pop('X',None)
    with R.App(o,eng+n) as c:
        c.send('project.open',{'path':src}); c.send('wait_idle'); ob=c.send('object.list'); ob=ob.get('objects',ob.get('items',[]))
        k=0
        for x in ob:
            kind=x.get('kind',x.get('type'))
            if kind=='aux' or x.get('is_infinite') or x.get('infinite'): continue
            p=d+'/solo%d.wav'%k; k+=1
            try: j=c.send('object.render_isolated',{'id':x['id'],'path':p,'sample_rate':48000}); r=c.send('job.wait',{'id':j['job_id'],'timeout_ms':60000})
            except Exception as e: out['solo%d %s'%(k-1,kind)]=str(e)[:90]; continue
            out['solo%d %s'%(k-1,kind)]=p if os.path.exists(p) else 'rien : '+json.dumps(r)[:120]
        k=0
        for x in ob:
            if x.get('parent_id') or x.get('parent') or x.get('kind',x.get('type')) not in ('group','clip'): continue
            seen=set(glob.glob(d+'/**/*.wav',recursive=True))
            try: c.send('consolidate.make',{'id':x['id']}); c.send('wait_idle'); 
            except Exception as e: out['cons%d'%k]=str(e)[:90]; k+=1; continue
            new=[f for f in glob.glob(d+'/**/*.wav',recursive=True) if f not in seen]; out['cons%d %s'%(k,x.get('kind',x.get('type')))]=new[0] if new else 'rien'; k+=1
        c.send('project.save')
    return out
eng=os.environ.get('ENG')
if eng:   # un processus par moteur : les arguments passent par l'environnement
    with ThreadPoolExecutor(3) as ex:
        for n,r in zip(names,ex.map(lambda n:side(n,eng),names)): json.dump(r,open(S+'/objs/%s-%s.json'%(n,eng),'w'))
    sys.exit()
import subprocess
ps=[] if os.environ.get('SEUL') else [subprocess.Popen([sys.executable,sys.argv[0],app,S]+names,env=dict(os.environ,ENG=e,OREF_ARGS=a)) for e,a in (('tk','--engine=tracktion'),('rs','--engine=rust'))]
[p.wait() for p in ps]
for n in names:
    a,b=(json.load(open(S+'/objs/%s-%s.json'%(n,e))) for e in ('tk','rs'))
    for k in sorted(set(a)|set(b)):
        x,y=a.get(k,'-'),b.get(k,'-')
        if not(x.endswith('.wav') and y.endswith('.wav')): print('?? ',n,k,'| tk',x[-90:],'| rs',y[-90:]); continue
        (u,su),(v,sv)=rd(x),rd(y); m=min(u.shape[1],v.shape[1]); d=np.abs(u[:,:m]-v[:,:m]).max(0); db=lambda z:20*np.log10(max(z,1e-9)); extra='' if u.shape==v.shape else ' long. %d/%d'%(u.shape[1],v.shape[1])
        print('ok ' if d.max()<1e-5 else 'NON',n,k,'écart %.1f dB, crête %.1f/%.1f%s'%(db(d.max()),db(np.abs(u).max()),db(np.abs(v).max()),extra), '' if d.max()<1e-5 else '%d éch. de %d à %d'%((d>1e-5).sum(),(d>1e-5).argmax(),m-(d>1e-5)[::-1].argmax()))
