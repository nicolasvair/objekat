import sys,json,copy,subprocess; sys.path.insert(0,'../moteur-rust-etape0')
import reference as R, numpy as np
from concurrent.futures import ThreadPoolExecutor as T
S=sys.argv[1]; d=json.load(open(S+'/live/projetA/projetA.objekat'))
def strip(i):
    i['plugins']=[]; i['sends']=[]
    for c in i['kind'].get('children',[]): strip(c)
def rend(tag,e,b,sec):
    f=f'{S}/live/bis/z{tag}.objekat'; json.dump(e,open(f,'w')); o=f'{S}/live/bis/z{tag}_{b}.wav'; subprocess.run(['build/op-proto','render',f,o,f'--seconds={sec}',f'--block={b}'],capture_output=True); return R.read(o)[0]
def cmp(tag,e,b=32,sec=60):
    x,y=rend(tag,e,b,sec),rend(tag,e,512,sec); n=min(x.shape[1],y.shape[1]); q=np.abs(x[:,:n]-y[:,:n]).max(0); w=np.where(q>1e-5)[0]; return round(R.db(q.max()+1e-12),1),len(w),[round(v/48000,3) for v in w[[0,-1]]] if len(w) else ''
e=copy.deepcopy(d); [strip(i) for i in e['items']]; print('sans aucun plugin ni envoi',cmp('np',e))
print('même bloc deux fois : %.1f'%R.db(np.abs(rend('d1',d,512,30)-rend('d2',d,512,30)).max()+1e-12))
def one(k):
    i=d['items'][k]
    if i.get('isMuted') or i['startTime']>58: return
    r=cmp('o%d'%k,dict(d,items=[i])); return k,i['kind']['type'],[p['name'] for p in i['plugins']],r
with T(4) as t:
    for r in t.map(one,range(len(d['items']))):
        if r and r[3][1]: print(r)
