# Blocs manqués en cadence réelle (carte simulée, muette), sans puis avec isolation, en alternant. À lancer machine calme : un build ou un export fausse tout.
#   manques.py PROJET SECONDES TOURS [DÉPART en s] [hôtes]
import sys,os,json,subprocess; H=os.path.dirname(os.path.abspath(__file__)); f,sec,n,*r=sys.argv[1:]; at=float(r[0]) if r else 0; hs=(r[1] if len(r)>1 else "0,4").split(",")
for k in range(int(n)):
    for h in hs:   # SCRIPT="; 480000 kill 1" ajoute une panne
        o=subprocess.run([H+"/../../moteur-rust-proto/build/op-proto","session",f,"--script=0 play %d"%int(at*48000)+os.environ.get("SCRIPT",""),"--device=paced","--block=512","--seconds="+sec]+(["--isole="+h] if h!="0" else []),capture_output=True,text=True).stdout
        j=json.loads(o[o.index('{"live_block"'):]); j["calls"]=sum(1 for c in j.get("calls",[]) if c[-1]); j["silent_calls"]=sum(j["silent_calls"]) if isinstance(j.get("silent_calls"),list) else j.get("silent_calls"); j["log"]=str(j.get("log"))[:300] if os.environ.get("SCRIPT") else None; print("isolé en %s"%h if h!="0" else "sans    ",{a:j.get(a) for a in ("rms","feed_missed","over_budget","late_callbacks","p99","max","cores","host_cores","calls","silent_calls","late_serves","worst_serve_ms","hosts","log") if a in j},flush=True)
