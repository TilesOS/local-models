"""Time a three-message conversation about a long document, one model at a time.

python3 checks/bench.py out.jsonl [model ...] [-- option=value ...]

Each line has seconds to load, then for every message: seconds to the first token, prompt
tokens, tokens per second and the text. Replies are greedy so runs can be compared.
"""
import json,subprocess,sys,time
from pathlib import Path
root=Path(__file__).resolve().parents[1]
python=Path.home()/"Documents/Agents/Local Models/runtime/app-omlx-mac26-arm64@36/bin/python"
models={m["id"]:m for m in json.loads((root/"models.json").read_text())}
# A fixed document, so runs from different versions of the project match.
text=subprocess.run(["git","show","c3c4a16:README.md"],cwd=root,capture_output=True,text=True,check=True).stdout
questions=["Here is a manual.\n\n"+text+"\n\nSummarise it in five short bullet points.",
           "Which keyboard shortcut unloads the model? Answer in one sentence.",
           "Now write a 150 word introduction to the app for a new user."]

def run(m,options):
    begun=time.monotonic()
    child=subprocess.Popen([python,"-I","-B","-u",root/"worker.py",m["id"],json.dumps(options)],
                           stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
    memory=0
    def read():
        nonlocal memory
        line=child.stdout.readline()
        if not line:raise RuntimeError("worker exited")
        e=json.loads(line);memory=max(memory,e.get("bytes",0))
        if e["kind"]=="fatal":raise RuntimeError(e["text"])
        return e
    try:
        while read()["kind"]!="ready":pass
        row=dict(model=m["id"],options=options,load=round(time.monotonic()-begun,2),turns=[])
        messages=[]
        for n,q in enumerate(questions,1):
            messages.append({"role":"user","content":q})
            # Inkling reasons a little even with thinking off.
            limit=4000 if m["family"]=="ollama" else 1500 if m["thinking"]=="always" else 260
            child.stdin.write(json.dumps({"id":n,"messages":messages,"options":{"limit":limit,"custom":True,"temp":0,"topP":1,"topK":1}})+"\n");child.stdin.flush()
            answer=""
            while True:
                e=read()
                if e["kind"]=="delta":answer+=e["text"]
                if e["kind"]=="error":raise RuntimeError(e["text"])
                if e["kind"]=="done":break
            s=e["stats"]
            row["turns"].append(dict(first=round(s["first"],2),prompt=s.get("prompt"),output=s["output"],tps=round(s.get("tps") or 0,1),
                                     seconds=round(s["seconds"],2),reused=s.get("reused"),text=answer))
            messages.append({"role":"assistant","content":answer})
        child.stdin.write(json.dumps({"id":99,"messages":[{"role":"user","content":"Say OK."}],"options":{"limit":400}})+"\n");child.stdin.flush()
        while read()["kind"] not in ("done","error"):pass
        row["memory"]=round(memory/2**30,1)
        return row
    finally:
        child.stdin.close()
        try:child.wait(25)
        except subprocess.TimeoutExpired:child.kill()

if __name__=="__main__":
    args=sys.argv[1:]
    extra=args[args.index("--")+1:] if "--" in args else []
    names=args[1:args.index("--")] if extra else args[1:]
    options={}
    for item in extra:
        k,v=item.split("=",1)
        try:options[k]=json.loads(v)
        except ValueError:options[k]=v
    with open(args[0],"a") as out:
        for name in names or models:
            try:row=run(models[name],options)
            except Exception as e:row=dict(model=name,options=options,error=str(e)[:300])
            out.write(json.dumps(row,ensure_ascii=False)+"\n");out.flush()
            if "error" in row:print(name,"FAILED",row["error"],flush=True);continue
            print(f"{name:8} load {row['load']:5.1f}s  mem {row['memory']:4.1f}  "+"  ".join(f"[{t['prompt']}p first {t['first']:.2f}s {t['tps']:.0f}/s]" for t in row["turns"]),flush=True)
