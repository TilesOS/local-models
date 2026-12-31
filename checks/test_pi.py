"""Real Pi, real Muse: fix a small project, then answer about it. Prints what each request cost.

python3 checks/test_pi.py [effort] [-- option=value ...]    options go to the worker, such as helper=false
"""
import json,os,subprocess,sys,tempfile,time
from pathlib import Path
root=Path(__file__).resolve().parents[1]
python=Path.home()/"Documents/Agents/Local Models/runtime/app-omlx-mac26-arm64@36/bin/python"
args=sys.argv[1:];options={}
if "--" in args:
    i=args.index("--");options={k:json.loads(v) for k,v in (a.split("=") for a in args[i+1:])};args=args[:i]
effort=args[0] if args else "high"
files={"cart.py":'''"""A shopping cart."""


class Cart:
    def __init__(self, items=[]):
        self.items = items

    def add(self, name, price, count=1):
        self.items.append((name, price, count))

    def total(self, discount=0):
        """Sum of price times count, less a percentage discount."""
        total = sum(price for _, price, count in self.items)
        return round(total - discount, 2)

    def remove(self, name):
        for item in self.items:
            if item[0] == name:
                self.items.remove(item)
''',"test_cart.py":'''import unittest
from cart import Cart


class CartTest(unittest.TestCase):
    def test_total(self):
        c = Cart()
        c.add("tea", 3.5, 2)
        c.add("cup", 10)
        self.assertEqual(c.total(), 17.0)
        self.assertEqual(c.total(discount=10), 15.3)

    def test_carts_are_separate(self):
        Cart().add("tea", 1)
        self.assertEqual(Cart().total(), 0)

    def test_remove_all(self):
        c = Cart()
        for _ in range(3):
            c.add("tea", 1)
        c.remove("tea")
        self.assertEqual(c.items, [])


if __name__ == "__main__":
    unittest.main()
'''}
def pi(folder,text,more=()):
    begun=time.monotonic()
    p=subprocess.run(["/bin/bash",root/"pi","muse","--session-dir",sessions,"--mode","json","--thinking",effort,*more,"-p",text],cwd=folder,capture_output=True,text=True,stdin=subprocess.DEVNULL,timeout=900)
    turns,tools,last,errors,args=[],[],"",[],{}
    for line in p.stdout.splitlines():
        e=json.loads(line)
        if e.get("type")=="tool_execution_start":args[e["toolCallId"]]=e["args"]
        if e.get("type")=="tool_execution_end":
            tools.append((e["toolName"],e.get("isError")))
            if e.get("isError"):print("  failed call:",e["toolName"],json.dumps(args.get(e["toolCallId"]))[:200],"->",str(e.get("result"))[:200])
        if e.get("type")=="message_end" and e["message"]["role"]=="assistant":
            m=e["message"];turns.append(m["usage"]);last="".join(c.get("text","") for c in m["content"]) or last
            if m.get("errorMessage"):errors.append(m["errorMessage"])
    if p.returncode or errors:print("  Pi:",p.returncode,errors,p.stderr[-600:])
    return time.monotonic()-begun,turns,tools,last
worker=subprocess.Popen([python,"-I","-B","-u",root/"worker.py","muse",json.dumps(options)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
try:
    while (e:=json.loads(worker.stdout.readline()))["kind"]!="ready":assert e["kind"]!="fatal",e
    import threading;peak=[0]
    def drain():
        for line in worker.stdout:peak[0]=max(peak[0],json.loads(line).get("bytes",0))
    threading.Thread(target=drain,daemon=True).start()
    ok=True
    with tempfile.TemporaryDirectory() as d,tempfile.TemporaryDirectory() as sessions:
        for n,t in files.items():(Path(d)/n).write_text(t)
        for text,more in (("The tests in test_cart.py fail. Fix cart.py without changing the tests, and run them. Also add a package.json with the name \"cart\", version \"1.0.0\" and an empty dependencies object.",()),
                          ("In one sentence, what were the bugs?",("--continue",))):
            took,turns,tools,last=pi(d,text,more)
            print(f"  {took:.0f}s, {len(turns)} requests, tools {[t+('!' if bad else '') for t,bad in tools]}")
            for u in turns:print(f"    read {u['input']} new + {u['cacheRead']} kept, wrote {u['output']}")
            print("   ",last.strip()[:300].replace("\n"," "))
        r=subprocess.run([sys.executable,"-B","-m","unittest","-q"],cwd=d,capture_output=True,text=True)
        same=(Path(d)/"test_cart.py").read_text()==files["test_cart.py"]
        try:package=json.loads((Path(d)/"package.json").read_text())=={"name":"cart","version":"1.0.0","dependencies":{}}
        except (OSError,ValueError):package=False
        ok=r.returncode==0 and same and package
        print(f"{'ok  ' if ok else 'FAIL'} effort {effort} {options or ''}: tests pass {r.returncode==0}, tests untouched {same}, package.json right {package}, peak {peak[0]/2**30:.1f} GiB")
finally:
    worker.stdin.close();worker.wait(25)
sys.exit(not ok)
