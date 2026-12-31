"""Exercise a staged update in a disposable directory, never the active model store."""
import sys,pathlib,tempfile,subprocess
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import manage
with tempfile.TemporaryDirectory() as d:
    manage.STORE=pathlib.Path(d)
    for name in sys.argv[1:]:
        version=manage.release(name)["version"]
        print("Staging",name,version,flush=True)
        manage.install(name,version)
        binary=manage.installed(name,version)
        print("Verified",binary.name,flush=True)
        if name=="llama":
            subprocess.run([binary,"--version"],check=True)
