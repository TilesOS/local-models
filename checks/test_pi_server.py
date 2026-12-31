"""Muse's local address with the real model: hanging up, a chat too long to fit, and the app's own chat beside Pi."""
import http.client,json,subprocess,sys,threading,time,queue
from pathlib import Path
root=Path(__file__).resolve().parents[1]
home=Path.home()/"Documents/Agents/Local Models"
w=subprocess.Popen([home/"runtime/app-omlx-mac26-arm64@36/bin/python","-I","-B","-u",root/"worker.py","muse"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
events=queue.Queue()
def read():
    for line in w.stdout:events.put(json.loads(line))
threading.Thread(target=read,daemon=True).start()
def until(*kinds):
    text=""
    while True:
        e=events.get(timeout=90)
        if e["kind"]=="delta":text+=e["text"]
        assert e["kind"]!="fatal",e
        if e["kind"] in kinds:return e,text
def app(n,text):
    w.stdin.write(json.dumps({"id":n,"messages":[{"role":"user","content":text}],"options":{}})+"\n");w.stdin.flush()
def ask(content,stream=False,tokens=400):
    c=http.client.HTTPConnection("127.0.0.1",11502,timeout=120)
    c.request("POST","/v1/chat/completions",json.dumps({"model":"muse-glimmer-1.5","messages":[{"role":"user","content":content}],"max_tokens":tokens,"stream":stream,"reasoning_effort":"low"}),{"Authorization":"Bearer "+key})
    return c,c.getresponse()
def answer(content):
    c,r=ask(content);out=json.loads(r.read());c.close();return r.status,out
try:
    until("ready");key=json.loads((home/"pi/muse/models.json").read_text())["providers"]["local-models"]["apiKey"]
    status,out=answer("What is 7 + 5? Reply with just the number.");assert status==200 and "12" in out["choices"][0]["message"]["content"],out;print("ok   answers",flush=True)
    c,r=ask("Write a 3000 word story.",True,8000);r.read(4000)
    app(1,"Say hi.");e,_=until("error","done");assert e["kind"]=="error" and "Pi" in e["text"],e;print("ok   the app says the model is busy with Pi")
    t=time.monotonic();r.close();c.close();status,out=answer("What is 2 + 2? Reply with just the number.");took=time.monotonic()-t
    assert status==200 and "4" in out["choices"][0]["message"]["content"] and took<15,(took,out);print(f"ok   hanging up frees the model, next answer {took:.1f}s")
    t=time.monotonic();status,out=answer("word "*70000);assert status==400 and "exceeds the context window" in out["error"]["message"],out;print(f"ok   too long is refused in {time.monotonic()-t:.1f}s")
    app(2,"What is 3 + 4? Reply with just the number.");e,text=until("error","done");assert e["kind"]=="done" and "7" in text,(e,text);print("ok   the app's own chat works afterwards")
    print("All passed")
finally:
    w.stdin.close();w.wait(25)
