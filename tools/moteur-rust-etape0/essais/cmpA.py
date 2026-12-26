import sys; sys.path.insert(0,'../moteur-rust-etape0')
import reference as R, numpy as np
S=sys.argv[1]; A,X=R.read(S+'/live/F0.wav')[0],R.read(S+'/live/FR.wav')[0]; n=min(A.shape[1],X.shape[1]); e=np.abs(A[:,:n]-X[:,:n]).max(0); k=np.where(e>1e-5)[0]
g=np.split(k,np.where(np.diff(k)>2000)[0]+1) if len(k) else []; m=np.ones(n,bool)
for x in g: m[x[0]:x[-1]+1]=False
print('max %.1f'%R.db(e.max()),'hors passages %.1f'%R.db(e[m].max()+1e-12),len(k),'soit %.3f %%'%(100*len(k)/n),[(round(x[0]/48000,3),int(x[-1]-x[0]+1),round(R.db(e[x].max()),1)) for x in g][:40])
