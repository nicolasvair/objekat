# Un projet est-il sensible à presque rien ? Le prototype contre lui-même : objets de premier niveau baissés de 1e-5 dB (-119 dB d'écart en linéaire), puis blocs de 256 et de 64.
# Deux moteurs justes ne peuvent pas s'accorder mieux que cela.   sensible.py PROJET.objekat SECONDES [RENDU_DE_L_APP.wav]
import json,sys,os,subprocess; H=os.path.dirname(os.path.abspath(__file__))+"/.."; sys.path.insert(0,H); import reference as ref, numpy as np
f,end,*T=sys.argv[1:]; p=json.load(open(f)); g=os.path.splitext(f)[0]
for x in p["items"]: x["volume"]=x.get("volume",0)-1e-5
json.dump(p,open(g+"_eps.objekat","w")); J={"base":(f,512),"gain":(g+"_eps.objekat",512),"bloc 256":(f,256),"bloc 64":(f,64)}
P=[subprocess.Popen([H+"/../moteur-rust-proto/build/op-proto","render",a,g+"_"+k.replace(" ","")+".wav","--seconds="+end,"--block=%d"%b,"--compat","--amorce"],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL) for k,(a,b) in J.items()]; assert not any([q.wait() for q in P])
w={k:ref.read(g+"_"+k.replace(" ","")+".wav")[0] for k in J}
if T: w["app"]=ref.read(T[0])[0]
for k in list(w)[1:]:
    m=min(w["base"].shape[1],w[k].shape[1]); d=np.abs(w["base"][:,:m]-w[k][:,:m]).max(0); i=np.flatnonzero(d>1e-5); print("%-9s écart %6.1f  1er > -100 dB : %s"%(k,ref.db(d.max()),"%.4f"%(i[0]/48000) if len(i) else "-"))
