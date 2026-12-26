import sys,types,json,subprocess; sys.path.insert(0,"../moteur-rust-etape0"); import reference as ref,numpy as np,os
S="/private/tmp/claude-501/s/870387511375/scratchpad"
def cle_proc3(b):
    i=b.add("tone",0,0,3); b.fx(i,ref.LIMITER); p=b.fx(i,"AudioUnit:Effects/aumf,FC2p,FabF"); q=b("plugin.get_params",plugin=p)["params"]
    print([(x["name"],x["value"]) for x in q if any(w in x["name"].lower() for w in("side","thresh","ratio","audition"))][:14])
    for x in q:
        n=x["name"].lower()
        if n in ("side chain input","side chain expert mode") : b("plugin.set_param",plugin=p,index=x["index"],value=x.get("max",1))
        if n=="threshold": b("plugin.set_param",plugin=p,index=x["index"],value=.3)
    ref.cle(b,i,p,b.add("burst",1,.2,2.4)); a=b.aux(0,5,6); b.send(i,a,-9); w=ref.wet(b,i,a); b.fx(w,"AudioUnit:Effects/aumf,FQ4p,FabF")
ref.PROJECTS.append(cle_proc3)
o=types.SimpleNamespace(app=S+"/dd-main/Build/Products/Release/objekat.app",work=S+"/ref",tag="M",jobs=1)
print(ref.build(o,cle_proc3)); print(ref.render(o,cle_proc3)); o.tag="M2"; print(ref.render(o,cle_proc3))
