"""Smoke test each actual model one at a time from a clean environment."""
import json,sys,os,subprocess as sp, pathlib,time,socket,signal
root=pathlib.Path(__file__).resolve().parents[1]
if os.environ.get("INSTALLED"):
    root=pathlib.Path.home()/"Applications/Local Models.app/Contents/Resources"
agents=pathlib.Path.home()/"Documents/Agents"
python=agents/"Local Models/runtime/app-omlx-mac26-arm64@36/bin/python"
models=json.loads((root/"models.json").read_text())
env={"HOME":str(pathlib.Path.home()),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","USER":os.environ["USER"],"TMPDIR":os.environ["TMPDIR"]}
def timeout(signum,frame):
    raise TimeoutError()
signal.signal(signal.SIGALRM,timeout)
def run(m):
    print('Loading',m["id"],flush=True)
    t=time.monotonic()
    config={}
    if os.environ.get("CUSTOM"):
        config.update(custom=True,context=8192,limit=512,temp=0.1,seed=22,topK=20,topP=.9,
                      flash="on",cache="q8_0",kv=8,batch=512,profile="decode",helper=False)
    child=sp.Popen([python,'-I','-B','-u',root/'worker.py',m["id"],json.dumps(config)],cwd=agents,env=env,stdin=sp.PIPE,stdout=sp.PIPE,text=True)
    def read():
        line=child.stdout.readline()
        if not line: raise RuntimeError("Unexpected exit")
        event=json.loads(line)
        if event['kind'] in ('fatal','error'): raise RuntimeError(event['text'])
        return event
    try:
        signal.alarm(270)
        while read()['kind']!='ready':pass
        print('Ready',round(time.monotonic()-t,1),flush=True)
        if m.get("pi"):
            pi=sp.run([root/'pi',m["id"],"--help"],stdout=sp.PIPE,stderr=sp.STDOUT,env=env,cwd=pathlib.Path(__file__).resolve().parents[1],timeout=60,text=True)
            print('Pi',pi.returncode,pi.stdout[:190],flush=True)
            assert pi.returncode==0 and 'Usage:' in pi.stdout
        history=[]
        for prompt in ['What is 7 + 5? Reply with just the number.', 'Add one to your previous answer. Reply with just the number.']:
            history.append(dict(role="user",content=prompt))
            child.stdin.write(json.dumps(dict(id=len(history),messages=history,options=dict(config,limit=1024)))+'\n')
            child.stdin.flush()
            answer=""
            while True:
                e=read()
                if e['kind']=='done':break
                if e['kind']=='delta':answer+=e['text']
            print('Answer',repr(answer[:150]),flush=True)
            assert answer.strip(), "Empty reply"
            history.append(dict(role="assistant",content=answer))
    finally:
        signal.alarm(0)
        child.stdin.close()
        print("Exited",child.wait(timeout=25),flush=True)
        if 'port' in m:
            with socket.socket() as sock:
                assert sock.connect_ex(('127.0.0.1',m["port"]))!=0, "port still open"

failed=[]
for m in models:
    if len(sys.argv)>1 and m['id'] not in sys.argv[1:]:continue
    try:run(m)
    except Exception as e:
        print('FAIL',m['id'],repr(e),flush=True)
        failed.append(m["id"])
print('Failures',failed)
sys.exit(bool(failed))
