# Les blocs des deux moteurs ne tombent pas au même endroit du son (Tracktion retarde chaque branche, le nôtre prend de l'avance) : un plugin sensible à la
# coupure des blocs sonne alors un peu autrement. Ici, la grille du prototype décalée de k échantillons (--start) contre l'export de l'app.
#   grille.py PROJET.objekat EXPORT.wav SECONDES [pas [k1,k2,...]]
import sys,os,subprocess; H=os.path.dirname(os.path.abspath(__file__))+"/.."; sys.path.insert(0,H); import reference as ref, numpy as np
from concurrent.futures import ThreadPoolExecutor
f,w,end=sys.argv[1:4]; pas=int(sys.argv[4]) if len(sys.argv)>4 else 64; t=ref.read(w)[0]
def go(k):
    o="%s_g%d.wav"%(f[:-8],k); subprocess.run([H+"/../moteur-rust-proto/build/op-proto","render",f,o,"--seconds="+end,"--block=512","--compat","--amorce"]+(["--start=%.12f"%(k/48000)] if k else []),check=True,capture_output=True)
    y=ref.read(o)[0]; os.remove(o); a=t[:,k:]; m=min(a.shape[1],y.shape[1]); d=np.abs(a[:,24000:m]-y[:,24000:m]).max(0); return round(float(ref.db(d.max()+1e-12)),1),k
with ThreadPoolExecutor(4) as p: r=list(p.map(go,(map(int,sys.argv[5].split(",")) if len(sys.argv)>5 else range(0,512,pas))))
print(os.path.basename(f),"écart par décalage de grille :",{k:d for d,k in r},"| meilleur",min(r))
