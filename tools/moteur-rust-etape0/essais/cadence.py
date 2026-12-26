# Une session cadencée (aucun son) d'un vrai projet, à son passage le plus chargé : coût, manques, blocs lents, pires appels [total, aller, plugin, retour en ms].   essais/cadence.py PROJET SECONDES --device=paced [--isole=4]   (depuis moteur-rust-proto/)
import sys,os,json,subprocess
f,secs,*x=sys.argv[1:]; secs=float(secs); p=json.load(open(f)); 
def every(v):
    for i in v:
        yield i
        yield from every(i["kind"].get("children",[]))
v=[(i["startTime"],i["startTime"]+i["duration"]) for i in every(p["items"]) if not i.get("isMuted") and i["duration"]<1e5]
t=max(range(0,int(max(b for _,b in v))+1),key=lambda t:sum(max(0,min(b,t+secs)-max(a,t)) for a,b in v))
s=[y for y in x if y.startswith("+")]; x=[y for y in x if not y.startswith("+")]
r=subprocess.run(["build/op-proto","session",f,"--script=0 play %d"%(t*48000)+"".join("; "+y[1:] for y in s),"--seconds=%g"%secs]+x,capture_output=True,text=True)
if r.returncode: print("code",r.returncode,r.stderr[-600:]); sys.exit(1)
j=json.loads(r.stdout[r.stdout.index('{"live'):]); print("t=%d"%t," ".join(x),{k:j.get(k) for k in("plugins","cores","host_cores","feed_missed","over_budget","late_callbacks","max","rms","hosts","restated")},"muets",sum(j.get("silent_calls",[])),[(n,c) for n,c in zip(j["names"],j.get("silent_calls",[])) if c>0][:12]); print("   blocs lents",j["worst_serve_ms"],len(j["late_serves"]),j["late_serves"][:8]); C=j.get("calls",[]); print("   pires appels",sorted([(*c,n) for c,n in zip(C,j["names"])],reverse=True)[:6])
