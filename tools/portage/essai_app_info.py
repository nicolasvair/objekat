#!/usr/bin/env python3
"""L'app se lance, répond à `app.info` à son adresse habituelle, refuse un mauvais jeton, et s'arrête. Dossier utilisateur jetable.

    essai_app_info.py EXECUTABLE_OU_APP [CLÉ=VALEUR ...]        les champs attendus dans app.info
"""
import json, os, shutil, socket, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import app_launch
from objekat_cli import ObjekatClient

home = app_launch.temp_dir("obji"); env = app_launch.home_env(home); path = app_launch.address(app_launch.app_folder(env))
p = app_launch.launch(sys.argv[1], "--no-audio", "--language=en", env=env, log=None)
try:
    for _ in range(300):
        try: c = ObjekatClient(path, timeout=10).connect(); break
        except OSError: time.sleep(.1)
        if p.poll() is not None: sys.exit("l'app s'est arrêtée (code %s)" % p.returncode)
    else: sys.exit("pas de réponse en 30 s")
    info = c.send("app.info"); print(json.dumps(info, ensure_ascii=False, indent=1))
    assert info["api_socket"] == path and info["records_recent_projects"] is False and info["language"] == "en", info
    for want in sys.argv[2:]:
        k, v = want.split("=", 1); assert str(info[k]) == v, "%s = %s, attendu %s" % (k, info[k], v)
    if path.endswith(".port"):
        with socket.create_connection(("127.0.0.1", int(open(path).read().split()[0])), 10) as s:
            s.sendall(b'{"cmd":"app.info"}\n'); answer = s.makefile().read()
        assert json.loads(answer)["ok"] is False, answer
        print("sans le jeton : refusé")
    c.close()
    code = app_launch.stop(p)
    if os.name != "nt": assert code == 0 and not os.path.exists(path), "arrêt : code %s, adresse %s" % (code, os.path.exists(path))
finally:
    if p.poll() is None: p.kill(); p.wait()
    shutil.rmtree(home, ignore_errors=True)
print("ok")
