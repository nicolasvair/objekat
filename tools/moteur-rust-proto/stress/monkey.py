"""Un singe devant l'app : gestes tirés au hasard d'après la description que l'API donne d'elle-même, en lecture. monkey.py GRAINE0 N SECONDES [JOBS]
Une fois sur deux, « Latence complexe » : l'option, les latences, les sorties, les entrées écoutées et leurs groupes, les prises. OBJ_LATENCE=1 : toujours."""
import sys; sys.path.insert(0,__import__("os").path.dirname(__import__("os").path.abspath(__file__)))
from lib import *
import re,shutil,subprocess,socket,numpy as np; import mut
os.makedirs(os.environ["OBJ_STRESS_WORK"]+"/w",exist_ok=True)
os.chdir(os.environ["OBJ_STRESS_WORK"]+"/w")      # le singe enregistre des projets sous des noms relatifs
from concurrent.futures import ThreadPoolExecutor
eng,s0,N,T="rust",int(sys.argv[1]),int(sys.argv[2]),float(sys.argv[3]); J=int(sys.argv[4]) if len(sys.argv)>4 else 3
OK=re.compile(r"^(object|group|plugin|instrument|fxlink|send|stem|aux|automation|midi|edit|tab|clipboard|timesel|consolidate|solo|chain|comment|marker|selection|crossfade|transport|rec|input\.(enable|disable|monitor|host|pair|unpair|set_instrument|remove_instrument|set_monitor_gain)|audio\.set_(buffer_size|sample_rate)|audio\.virtual|project\.(set_tempo|save|get_state|new)|job\.(list|cancel))")
NO=re.compile(r"import_folder|replace_source|plugin\.scan|midi\.out|tab\.open|tab\.close|editor|list_available|ara|preset|wait|render_isolated|clipboard\.x|object\.add$|plugin\.add$|measure_loudness|project\.new|loudness")
W={"transport.play":25,"transport.stop":8,"transport.seek":25,"edit.undo":30,"edit.redo":18,"object.move":12,"object.trim":12,"object.split_at":10,"object.set_speed":8,"object.set_loop_range":8,"object.set_loop":8,"group.create":8,"object.duplicate":6,"object.remove":4,"plugin.set_param":12,"automation.set_points":10,"send.create":8,"tab.select":6,"object.set_reversed":6,"plugin.branch":5,"consolidate.make":3,"midi.add_note":10,"audio.set_buffer_size":2,"audio.set_sample_rate":1,"project.set_tempo":3}
IDENT=[("AudioUnit:Effects/aufx,lpas,appl","AudioUnit"),("AudioUnit:Effects/aufx,dely,appl","AudioUnit"),("AudioUnit:Effects/aufx,lmtr,appl","AudioUnit"),("compressor","TracktionInternal"),("4bandEq","TracktionInternal"),("reverb","TracktionInternal"),("delay","TracktionInternal"),("chorus","TracktionInternal")]
FILES=[f for f in mut.FILES if "consolide" not in f]
def session(seed):
    r=random.Random(seed); u=random.Random("latence %d"%seed); lat=u.random()<.5 or os.environ.get("OBJ_LATENCE")=="1"; base=r.choice(FILES); D="/tmp/singe_%s_%d"%(eng,seed); shutil.rmtree(D,ignore_errors=True); shutil.copytree(os.path.dirname(base),D); proj=D+"/"+os.path.basename(base)
    log=open(S+"/w/singe_%s_%d.log"%(eng,seed),"w"); n=ok=0; last=""; t0=time.time(); worst=(0,""); out=""
    try:
        with Run(eng,"g%s%d"%(eng[0],seed),bs=("%d,in:4,out:%d"%(u.choice([32,64,128,256,1024]),u.choice([2,4,6]))) if lat else r.choice([64,128,256,512,1024])) as q:
            q.c._sock.settimeout(90)
            def go(c,p,quiet=True):
                nonlocal n,ok,last,worst
                last=c+" "+json.dumps(p)[:900]; log.write("%.2f %s\n"%(time.time()-t0,last)); log.flush(); n+=1; t=time.time()
                try: x=q.c.send(c,p); ok+=1
                except ObjekatError as e: log.write("   -> %s\n"%str(e)[:160]); x=None
                d=time.time()-t
                if d>worst[0]: worst=(d,last[:120])
                return x
            try:
                q.open(proj); cm=q("help"); cm=cm.get("commands",cm); cm=[(c.get("name") or c.get("cmd"),c.get("params",[])) for c in cm]; cm=[(a,b) for a,b in cm if OK.match(a) and not NO.search(a)]; wt=[W.get(a,1) for a,_ in cm]
                q("perf.audio_probe",action="reset"); go("transport.play",{"seconds":0.0}); ids={}; 
                def refresh():
                    d=go("project.get_state",{}) or {}; ids.clear(); I=ids.setdefault
                    def f(o):
                        i=o.get("id")
                        if not isinstance(i,str): return
                        t="plugin" if "identifier" in o else "note" if "pitch" in o else "stem" if "routeToMain" in o or ("gainDb" in o and "name" in o) else "object" if "startTime" in o and "kind" in o else "autre"
                        I(t,[]).append(i); I("tous",[]).append(i)
                        if t=="object" and o["kind"].get("type")=="aux": I("aux",[]).append(i)
                        if t=="object" and o["kind"].get("type")=="midiClip": I("midi",[]).append(i)
                        if t=="object" or t=="stem":
                            mut.walk({"a":[o.get(k,[]) for k in("plugins","instruments","zoneInstruments")]},lambda z:I("hp",[]).append((i,z["id"])) if "identifier" in z else None)
                    mut.walk(d.get("state",d),f)
                    tb=go("tab.list",{}) or {}; ids["tab"]=[x["id"] for x in (tb.get("tabs") or []) if "id" in x]
                num=lambda:r.choice([0,-1,1,.5,-3600,3600,1e-9,1/48000,1e9,-1e9,1e-3]) if r.random()<.18 else r.uniform(-1,5)
                def val(cmd,nm,ty,hp):
                    P=lambda k:r.choice(ids.get(k) or ids.get("tous") or ["x"])
                    if r.random()<.02: return r.choice(["",-1,"NaN",[],"00000000-0000-0000-0000-000000000000"])
                    if nm=="host": return hp[0]
                    if nm=="plugin": return hp[1]
                    if nm=="aux" or nm=="to" and cmd[:4]=="send": return P("aux")
                    if nm in("ids","objects") : return list(dict.fromkeys(P("midi" if cmd[:4]=="midi" else "object") for _ in range(r.randint(1,4))))
                    if nm=="note_ids": return [P("note") for _ in range(r.randint(1,4))]
                    if nm=="stem": return P("stem")
                    if nm=="block": return P("plugin")
                    if nm=="id": return P("tab") if cmd[:3]=="tab" else P("stem") if cmd[:4]=="stem" else P("midi") if cmd[:4]=="midi" else P("object")
                    if "array<uuid>" in ty or "uuid[]" in ty: return [P("plugin" if "plugin" in nm else "object") for _ in range(r.randint(1,3))]
                    if "uuid" in ty: return P("object")
                    if nm=="param": return r.choice(["volume","pan","speed","send:"+P("aux"),"plugin:%s:0"%hp[1]])
                    if nm=="points": return [{"t":num(),"v":r.choice([num(),r.uniform(-48,6),r.random()]),"c":r.uniform(-1,1)} for _ in range(r.choice([0,1,3,30]))]
                    if nm=="ratio": return r.choice([.01,.25,.5,.99,1,1.01,2,4,100,0,-1])
                    if nm=="bpm" or cmd=="project.set_tempo": return r.choice([1,30,119.9,120,300,999,0])
                    if nm=="sample_rate": return r.choice([44100,48000,96000])
                    if nm in("size","frames","samples") and ty=="int": return r.choice([32,64,128,256,512,1024,2048])
                    if "bool" in ty: return r.random()<.5
                    if ty=="int": return r.choice([0,1,2,3,5,12,60,-1,100000]) if r.random()<.5 else r.randint(0,6)
                    if "array<int>" in ty: return [r.randint(0,6) for _ in range(3)]
                    if "number" in ty or ty=="double": return num()
                    if nm=="position": return r.choice(["input","pre_fader","post_fader"])
                    if nm in("mode","channel_mode"): return r.choice(["lr","l","r","c","mono","left","right","sum","replace","add"])
                    if nm=="in" or nm=="out": return r.choice(["linear","sCurve","convex"])
                    if nm in("name","text"): return r.choice(["a","","é"*300])
                    if nm=="face": return r.choice(["gain","gain_pan_mute"])
                    return r.choice(["a","0","1"])
                def drop(on):
                    x=go("rec.drop",{"lane":u.randint(8,20),"time":u.uniform(0,3),"first":u.randint(0,3),"count":1,"visible_secs":20}) or {}
                    h=x.get("group") or x.get("id") or (x.get("groups") or [None])[0]; h=h.get("id") if isinstance(h,dict) else h
                    if h: go("rec.arm",{"group":h,"on":True}); go("rec.monitor",{"group":h,"on":on})
                def latency():
                    SZ=[0,16,32,64,128,256,512,1024,2048]; z=u.random(); st=lambda:u.choice(ids.get("stem") or ["x"]); on=u.random()<.6; f=u.choice([dict(first=u.randint(0,3)),dict(first=u.choice([0,2]),count=2)])
                    if z<.05: go("input.enable",{})
                    elif z<.12: go("audio.set_complex_latency",{"on":u.random()<.75,"input_latency":u.choice(SZ)})
                    elif z<.32: go("stem.set_latency",{"id":st(),"frames":u.choice(SZ)})
                    elif z<.50: go("stem.set_output",{"id":st(),"output":u.choice(["main","none","1-2","3-4","5-6","7-8"])})
                    elif z<.68: go("input.monitor",dict(f,on=on))
                    elif z<.72:
                        go("input.group.create",{"inputs":[{"first":0,"count":u.choice([1,2])},{"first":u.choice([2,3])}]})
                    elif z<.80:
                        live=[g["id"] for g in (go("input.group.list",{}) or {}).get("groups",[])]
                        if live: go("input.group.monitor",dict({"group":u.choice(live),"on":on},**(dict(first=0) if u.random()<.3 else {})))
                    elif z<.84:
                        x=go("input.host",f) or {}; h=x.get("host_id")
                        if h: i=u.choice(IDENT); go("plugin.add",{"host":h,"identifier":i[0],"format":i[1]})
                    elif z<.87: drop(on)
                    elif z<.90: go("audio.set_buffer_size",{"frames":u.choice(SZ[2:])}); go("input.enable",{})
                    elif z<.94:
                        go("input.enable",{}); drop(on)
                        if go("rec.start",{}) is None: go("project.save_as",{"path":D+"/s%d/s.objekat"%n}); go("rec.start",{})
                        for _ in range(u.randint(0,3)): go(u.choice(["input.monitor","input.group.list"]),dict(f,on=on)); time.sleep(u.uniform(0,.3))
                        go("rec.stop",{})
                    elif z<.97: [go("edit.undo",{}) for _ in range(u.randint(1,8))]
                    else: go("transport.play",{"seconds":u.uniform(0,3)})
                if lat: go("input.enable",{}); go("audio.set_complex_latency",{"on":True,"input_latency":u.choice([0,64,512])})
                refresh(); exp=0
                while time.time()-t0<T+15 and time.time()-t0-0<T+15:
                    if n%14==13: refresh()
                    if lat and u.random()<.4: latency(); continue
                    z=r.random(); hp=r.choice(ids.get("hp") or [(r.choice(ids.get("object") or ["x"]),"x")])
                    if z<.05: i=r.choice(IDENT); h=r.choice((ids.get("object") or ["x"])+(ids.get("stem") or [])); go("plugin.add",{"host":h,"identifier":i[0],"format":i[1]}); continue
                    if z<.08: go("object.add",{"path":r.choice([D+"/samples/"+f for f in os.listdir(D+"/samples")]),"lane":r.randint(0,8),"start":r.uniform(-.5,4)}); continue
                    if z<.095 and exp<4: exp+=1; go("export.run",{"path":D+"/e%d.wav"%exp,"format":"wav","bit_depth":24,"start":0,"end":3,"background":r.random()<.7}); continue
                    if z<.10: go("tab.new",{}); continue
                    if z<.115:
                        for _ in range(r.randint(5,25)): go(r.choice(["edit.undo","edit.undo","edit.redo"]),{})
                        continue
                    if z<.13:
                        for _ in range(20): go("transport.seek",{"seconds":r.uniform(0,4)})
                        continue
                    c,ps=r.choices(cm,wt)[0]; p={}
                    for a in ps:
                        nm,ty=a.get("name"),a.get("type","")
                        if a.get("required",True) or r.random()<.45: p[nm]=val(c,nm,ty,hp)
                    go(c,p)
                    if r.random()<.2: time.sleep(r.uniform(0,.15))
                q("wait_idle") if 0 else None
                st=q.st() if eng=="rust" else {}; go("transport.stop",{}); go("transport.play",{"seconds":0.0}); time.sleep(1); 
                if eng=="rust":
                    q("perf.audio_probe",action="dump",path=D+"/d.f32"); x=np.fromfile(D+"/d.f32","<f4"); 
                    if not np.isfinite(x).all(): out+=" NaN dans le son"
                out="ok missed %s mem %.0f"%(st.get("missed"),ru(q.pid)["foot"])+out
            except socket.timeout: subprocess.run(["sample",str(q.pid),"2","-file",S+"/w/singe_%s_%d.sample"%(eng,seed)],capture_output=True); out="*** GEL *** "+last[:300]
            except (ConnectionError,BrokenPipeError,OSError) as e: time.sleep(1); out="*** MORT %s *** %s"%(q.a.p.poll(),last[:300])
            except Exception as e: out="script : "+repr(e)[:300]
            if not q.alive() and "MORT" not in out: out="*** MORT %s *** "%q.a.p.returncode+last[:300]
            if "MORT" in out: shutil.copy(q.a.w+"/log",S+"/w/singe_%s_%d.applog"%(eng,seed))
    except Exception as e: out+=" lancement/arrêt : "+repr(e)[:200]
    shutil.rmtree(D,ignore_errors=True)
    return "%s %d %-16s %d gestes (%d acceptés), pire attente %.1f s [%s] : %s"%(eng,seed,os.path.basename(base)[:-8],n,ok,worst[0],worst[1][:70],out)
with ThreadPoolExecutor(J) as ex:
    for l in ex.map(session,range(s0,s0+N)): print(l,flush=True)
