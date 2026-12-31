"""Run against the signed app's shipped worker. Verify cancellation and port ownership."""
import json, os, signal, socket, subprocess, time
from pathlib import Path
home = Path.home()
exe = home / "Documents/Agents/Local Models/runtime/app-omlx-mac26-arm64@36/bin/python"
worker = home / "Applications/Local Models.app/Contents/Resources/worker.py"

def launch(name):
    return subprocess.Popen([exe,"-I","-B","-u",worker,name],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)

if __name__ == "__main__":
    with socket.socket() as existing:
        existing.bind(("127.0.0.1",9931))
        existing.listen(5)
        child=launch("qwen4")
        event=json.loads(child.stdout.readline())
        assert event["kind"]=="fatal" and "9931" in event["text"],event
        child.stdin.close()
        child.wait(15)
        assert existing.getsockname()[1]==9931
        print("Preserved the outside listener",flush=True)
    child=launch("qwen4")
    try:
        ready=json.loads(child.stdout.readline())
        assert ready["kind"]=="ready",ready
        child.stdin.write(json.dumps({"messages":[{"role":"user","content":"List the first 500 integers, one per line, starting at 1."}]})+"\n")
        child.stdin.flush()
        first=json.loads(child.stdout.readline())
        assert first["kind"]=="delta",first
    finally:
        t=time.monotonic()
        child.stdin.close()
        child.wait(timeout=25)
    with socket.socket() as check:
        assert check.connect_ex(("127.0.0.1",9931))!=0
    print("Interrupted an active response and closed port 9931 in %.2f seconds"%(time.monotonic()-t))
