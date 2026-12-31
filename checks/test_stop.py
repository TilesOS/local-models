"""Closing the app mid-reply must end the server, and a port someone else owns is left alone. INSTALLED=1 checks the installed app."""
import json, os, signal, socket, subprocess, time
from pathlib import Path
home = Path.home()
exe = home / "Documents/Agents/Local Models/runtime/app-omlx-mac26-arm64@36/bin/python"
root = home / "Applications/Local Models.app/Contents/Resources" if os.environ.get("INSTALLED") else Path(__file__).resolve().parents[1]
worker = root / "worker.py"

def launch(name):
    return subprocess.Popen([exe,"-I","-B","-u",worker,name],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)

def until(child, *kinds):
    for line in child.stdout:
        event = json.loads(line)
        if event["kind"] in kinds or event["kind"] in ("fatal", "error"):
            return event
    raise RuntimeError("The worker exited early")

if __name__ == "__main__":
    with socket.socket() as existing:
        existing.bind(("127.0.0.1",9931))
        existing.listen(5)
        child=launch("qwen4")
        event=until(child,"fatal")
        assert event["kind"]=="fatal" and "9931" in event["text"],event
        child.stdin.close()
        child.wait(15)
        assert existing.getsockname()[1]==9931
        print("Preserved the outside listener",flush=True)
    child=launch("qwen4")
    try:
        ready=until(child,"ready")
        assert ready["kind"]=="ready",ready
        child.stdin.write(json.dumps({"id":1,"options":{},"messages":[{"role":"user","content":"List the first 500 integers, one per line, starting at 1."}]})+"\n")
        child.stdin.flush()
        first=until(child,"delta")
        assert first["kind"]=="delta",first
    finally:
        t=time.monotonic()
        child.stdin.close()
        child.wait(timeout=25)
    with socket.socket() as check:
        assert check.connect_ex(("127.0.0.1",9931))!=0
    print("Interrupted an active response and closed port 9931 in %.2f seconds"%(time.monotonic()-t))
