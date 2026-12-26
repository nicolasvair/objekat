import sys,os,re,glob
W='/Users/nicolasvair/Documents/Xcode/Objekat/objekat-moteur-rust/tools/'
sys.path.insert(0,W+'moteur-rust-etape0'); import numpy as np
from reference import read,diff
src=open(W+'moteur-rust-proto/verify.py').read(); KNOWN=eval(re.search(r'KNOWN = (\{.*?\n)# R',src,re.S).group(1))
S=sys.argv[1]; A,B=sys.argv[2:4]; bad=0;n0=0
for f in sorted(glob.glob(S+'/M/%s/*.wav'%A)):
    n=os.path.basename(f)[:-4]; g=S+'/M/%s/%s.wav'%(B,n)
    if not os.path.exists(g): print('absent',n); bad+=1; continue
    r,_=read(f); x,_=read(g); n0+=1
    if r.shape!=x.shape: print('longueur',n,r.shape,x.shape); bad+=1; continue
    for a,b in KNOWN.get(n,[]): x[:,a:b]=r[:,a:b]
    d=diff(r,x)
    if not d['same'] and d['max']>-100:
        e=np.abs(r-x).max(0)>1e-5; bad+=1; print('NON %-16s %.1f dBFS, %d éch., de %d à %d, décalage %s'%(n,d['max'],e.sum(),e.argmax(),len(e)-e[::-1].argmax(),d.get('lag')))
print(A,B,n0,'comparés,',bad,'hors seuil')
