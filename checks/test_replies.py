"""Stop, thinking, stats and memory against real models, one at a time.

python3 checks/test_replies.py bonsai inkling ...   (all models when none are named)
"""
import json,os,subprocess,sys,time
from pathlib import Path
root=Path(__file__).resolve().parents[1]
home=Path.home()
python=home/"Documents/Agents/Local Models/runtime/app-omlx-mac26-arm64@36/bin/python"
models={m["id"]:m for m in json.loads((root/"models.json").read_text())}

class Session:
    def __init__(self,name):
        self.child=subprocess.Popen([python,"-I","-B","-u",root/"worker.py",name],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        self.number=0
        self.memory=0
    def read(self):
        line=self.child.stdout.readline()
        assert line,"worker exited"
        e=json.loads(line)
        assert e["kind"] not in ("fatal","error"),e["text"]
        self.memory=e.get("bytes",self.memory)
        return e
    def write(self,obj):
        self.child.stdin.write(json.dumps(obj)+"\n");self.child.stdin.flush()
    def ask(self,messages,stop_after=None,**options):
        self.number+=1
        self.write({"id":self.number,"messages":messages,"options":options})
        out={"thought":"","delta":""};seen=0;stopped=None;begun=time.monotonic()
        while True:
            e=self.read()
            if e["kind"] in out:
                out[e["kind"]]+=e["text"];seen+=1
                if seen==stop_after:
                    self.write({"cancel":self.number});stopped=time.monotonic()
            if e["kind"]=="done":
                now=time.monotonic()
                return out["delta"],out["thought"],e["stats"],now-(stopped or begun)

def user(text):return {"role":"user","content":text}

def run(m):
    t=time.monotonic();s=Session(m["id"])
    try:
        while s.read()["kind"]!="ready":pass
        print(f"{m['id']}: ready {time.monotonic()-t:.1f}s",flush=True)
        first=[user("My codeword is PLUM. Write a 900 word story about a lighthouse.")]
        text,thought,stats,wait=s.ask(first,stop_after=40)
        assert stats["reason"]=="cancelled",stats
        print(f"  stopped in {wait:.2f}s after {stats['output']} pieces",flush=True)
        text=text or "The lamp turned."
        follow=first+[{"role":"assistant","content":text},user("What is my codeword? Reply with just that word.")]
        answer,thought,stats,wait=s.ask(follow,limit=1024)
        assert "plum" in answer.lower(),answer
        assert stats["prompt"]>20 and stats["output"]>0 and stats["tps"]>0,stats
        assert m["thinking"]!="toggle" or not thought.strip(),"thought with thinking off: "+thought[:80]
        print(f"  next answer {wait:.2f}s  {stats['tps']:.0f} tok/s  prompt {stats['prompt']}",flush=True)
        assert wait<20,"the engine kept working after Stop"
        if m["thinking"]!="none":
            answer,thought,stats,wait=s.ask([user("What is 17*3? Reply with just the number.")],thinking=True,limit=2048)
            assert "51" in answer and thought.strip(),(answer,thought[:80])
            assert not any(x in answer+thought for x in ("<think>","</think>","<|","|>")),(answer,thought[:200])
            print(f"  thinking {len(thought)} chars in {wait:.1f}s, answer {answer.strip()!r}",flush=True)
        until=time.monotonic()+6
        while not s.memory and time.monotonic()<until:s.read()
        assert s.memory>1e9,s.memory
        print(f"  memory {s.memory/2**30:.1f} GiB",flush=True)
    finally:
        s.child.stdin.close();s.child.wait(25)

failed=[]
for name in sys.argv[1:] or models:
    try:run(models[name])
    except Exception as e:
        failed.append(name);print("  FAIL",name,repr(e)[:400],flush=True)
print("Failures",failed)
sys.exit(bool(failed))
