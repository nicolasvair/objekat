# solo de chaque objet, export du mix : un moteur contre l'autre
import sys,os,json,shutil,argparse,subprocess
S,app=sys.argv[1:3]; names=sys.argv[3:]
src=open(S+'/rendus_objets.py').read(); exec(src[:src.index("app,S=")])
from concurrent.futures import ThreadPoolExecutor
def side(n,eng):
    d=S+'/solos/%s-%s'%(n,eng); shutil.rmtree(d,ignore_errors=True); shutil.copytree(S+'/M/projects/'+n,d); out={}
    with R.App(argparse.Namespace(app=app),eng+'s'+n) as c:
        c.send('project.open',{'path':d+'/'+n+'.objekat'}); c.send('wait_idle'); ob=c.send('object.list')['objects']
        if os.environ.get('DEEP'):
            ob=[]
            def w(o,top):
                if not top: ob.append({'id':o['id'],'kind':o['kind']['type'],'name':o.get('name','')})
                for z in o['kind'].get('children',[]): w(z,False)
            for o in json.load(open(d+'/'+n+'.objekat'))['items']: w(o,True)
            ob=ob[:5]
        for k,x in enumerate(ob):
            c.send('solo.clear'); c.send('solo.set',{'ids':[x['id']]}); c.send('wait_idle'); p=d+'/m%d.wav'%k
            j=c.send('export.run',{'path':p,'format':'wav','sample_rate':48000,'bit_depth':24,'dithering':False,'start':0,'end':4,'background':True}); r=c.send('job.wait',{'id':j['job_id'],'timeout_ms':60000})
            out['%d %s %s'%(k,x.get('kind',x.get('type')),x.get('name',''))]=p if os.path.exists(p) else json.dumps(r)[:150]
    return out
eng=os.environ.get('ENG')
if eng:
    with ThreadPoolExecutor(3) as ex:
        for n,r in zip(names,ex.map(lambda n:side(n,eng),names)): json.dump(r,open(S+'/solos/%s-%s.json'%(n,eng),'w'))
    sys.exit()
os.makedirs(S+'/solos',exist_ok=True)
[p.wait() for p in [subprocess.Popen([sys.executable]+sys.argv,env=dict(os.environ,ENG=e,OREF_ARGS=a)) for e,a in (('tk','--engine=tracktion'),('rs','--engine=rust'))]]
for n in names:
    a,b=(json.load(open(S+'/solos/%s-%s.json'%(n,e))) for e in ('tk','rs'))
    for k in a:
        if not(a[k].endswith('.wav') and b.get(k,'').endswith('.wav')): print('??',n,k,a[k][-120:],b.get(k)); continue
        u,v=rd(a[k])[0],rd(b[k])[0]; d=np.abs(u-v).max(0); f=lambda z:20*np.log10(max(z,1e-9)); print('ok ' if d.max()<1e-5 else 'NON',n,k,'%.1f dB, crête %.1f/%.1f'%(f(d.max()),f(np.abs(u).max()),f(np.abs(v).max())),'' if d.max()<1e-5 else '%d éch. de %d à %d'%((d>1e-5).sum(),(d>1e-5).argmax(),len(d)-(d>1e-5)[::-1].argmax()))
