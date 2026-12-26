import sys,os,json,shutil,argparse,time
APP,S=sys.argv[1:3]; src=open(S+'/rendus_objets.py').read(); exec(src[:src.index("app,S=")])
n=sys.argv[3] if len(sys.argv)>3 else 'groupes'
os.environ.update(OREF_ARGS='--engine='+os.environ.get('E','rust'),OREF_AUDIO='--virtual-audio')
d=S+'/encours'; shutil.rmtree(d,ignore_errors=True); shutil.copytree(S+'/M/projects/'+n,d)
with R.App(argparse.Namespace(app=APP),'enc') as c:
    c.send('project.open',{'path':d+'/'+n+'.objekat'}); c.send('wait_idle')
    def ex(p,**k): return c.send('export.run',dict({'path':d+'/'+p,'format':'wav','sample_rate':48000,'bit_depth':24,'dithering':False,'start':0,'end':5,'background':True},**k))
    w=lambda j:c.send('job.wait',{'id':j['job_id'],'timeout_ms':60000})
    print('arrêté',w(ex('a.wav')))
    st=lambda:{k:v for k,v in c.send('debug.engine_chain').items() if k in('missed','overruns','ready')} if 0 else None
    c.send('transport.play'); time.sleep(.6); p0=c.send('transport.state')
    x0=c.send('perf.xruns'); t=time.time()
    print('en lecture',str(w(ex('b.wav')))[:200]); print('direct',str(w(ex('c.wav',background=False)))[:300])
    p1=c.send('transport.state'); print('tête',p0,p1,'%.2f s écoulées'%(time.time()-t)); print('xruns',x0,c.send('perf.xruns'),{k:v for k,v in c.send('perf.audio_probe',{'action':'stats'}).items() if k in('missed','late_callbacks','odd_blocks','blocks')})
    ob=c.send('object.list')['objects']
    print('flac',str(w(ex('f.flac',format='flac')))[:200]); print('sonie',c.send('export.status'))
    j=ex('long.wav',end=3000); time.sleep(.5); print('statut',str(c.send('job.status',{'id':j['job_id']}))[:300]); t=time.time(); print('annule',c.send('export.cancel')); r=w(j); print('fin %.2f s'%(time.time()-t),str(r)[:300]); print('reste',[f for f in os.listdir(d) if 'long' in f])
    print('encore après',w(ex('e.wav'))); print(c.send('transport.state'))
    c.send('transport.stop')
a=rd(d+'/a.wav')[0]
for q in 'bce': b=rd(d+'/'+q+'.wav')[0]; print(q,a.shape,b.shape,np.abs(a[:,:min(a.shape[1],b.shape[1])]-b[:,:min(a.shape[1],b.shape[1])]).max())
os.system('afinfo %s/f.flac | egrep "Data format|audio bytes|estimated dur"; afconvert -f WAVE -d LEI24 %s/f.flac %s/f2.wav'%(d,d,d)); b=rd(d+'/f2.wav')[0]; print('flac',b.shape,np.abs(a-b).max() if a.shape==b.shape else '')
