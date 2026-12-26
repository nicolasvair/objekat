import subprocess,sys,time,threading,shutil,os
S=sys.argv[1]; APP=S+'/dd/Build/Products/Release/objekat.app'; REAL=os.path.expanduser('~/Library/objekat/Settings.xml')
B=lambda: subprocess.run(['pgrep','-x','xcodebuild|cargo|clang|swift-frontend'],capture_output=True).stdout!=b''
P={'dense':(S+'/ref/projects/dense/dense.objekat','0'),'projetA':(S+'/live/projetA/projetA.objekat','45')}
todo=[n for _ in range(3) for n in P]; T=time.time(); k=0
while todo and time.time()-T<1500:
    q=0
    while q<4 and time.time()-T<1500: q=0 if B() else q+1; time.sleep(2)
    n=todo[0]; p,f=P[n]; k+=1; seen=[]; stop=threading.Event()
    def w():
        while not stop.wait(.5):
            if B(): seen.append(1)
    t=threading.Thread(target=w); t.start(); shutil.copy(REAL,f'{S}/set_avant{k}.xml')
    inner=f'python3 compare_live.py run --real --sr 96000 --app {APP} --block 64 --seconds 8 --from {f} --hosts 0,2 {p}; cp "{REAL}" {S}/set_apres{k}.xml; lsof -c objekat -a -d txt 2>/dev/null | grep MacOS/objekat | awk "{{print \\$2,\\$NF}}" | sort -u'
    r=subprocess.run(['python3','../audio_state_guard.py','run','--','sh','-c',inner],capture_output=True,text=True); stop.set(); t.join()
    print('####',n,'essai',k,'REJETÉ (build)' if seen else 'VALIDE','charge %.1f'%os.getloadavg()[0]); print(r.stdout,r.stderr[-300:],'code',r.returncode,flush=True)
    if not seen: todo.pop(0)
print('reste',todo)
