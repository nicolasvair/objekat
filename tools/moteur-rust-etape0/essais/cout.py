import subprocess,json,statistics as st
S="/private/tmp/claude-501/s/870387511375/scratchpad/"; B={"avant":S+"head/tools/moteur-rust-proto/build/op-proto","après":"build/op-proto"}
P={"dense":(S+"ref/projects/dense/dense.objekat",8),"tilleul":(S+"reel/tilleul/tilleul.objekat",60),"bouleau":(S+"reel/bouleau/bouleau.objekat",60)}
for n,(p,s) in P.items():
    T={k:[] for k in B}
    for i in range(9):
        for k in (list(B) if i%2 else list(B)[::-1]):
            q=subprocess.run([B[k],"render",p,S+"c.wav","--seconds=%d"%s,"--block=128"],capture_output=True,text=True,check=True); T[k].append(json.loads(q.stdout)["render_ms"])
    a,b=(st.median(T[k]) for k in B); print(n,"avant %.1f ms, après %.1f ms, %+.1f %% ; min %.1f / %.1f"%(a,b,100*(b/a-1),min(T["avant"]),min(T["après"])),flush=True)
