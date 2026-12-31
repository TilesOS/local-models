"""One model per worker. JSON lines over private pipes, no web UI or shared daemon."""
import contextlib
import fcntl
import http.client
import json
import os
from pathlib import Path
import queue
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path.home() / "Documents/Agents"
SUPPORT = ROOT / "Local Models"
MODELS = {m["id"]:m for m in json.loads(Path(__file__).with_name("models.json").read_text())}
OUT = sys.stdout
LIMIT = 8192
HOST = "127.0.0.1"
# The helper is part of a signed macOS app. Never cache imports inside its bundle.
sys.dont_write_bytecode = True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import manage


def settings(spec, values):
    cfg = dict(context=262144 if spec["id"]=="flint" else 32768,limit=4096,profile="prefill",
               custom=False,temp=0.65,topP=0.95,topK=40,seed=-1,helper=True,effort="low",
               batch=2048,kv=0,flash="auto",cache="f16",threads=0,version="original")
    cfg.update(values)
    for name,low,high in (("temp",0,2),("topP",0.01,1),("topK",1,200),("seed",-1,2**31-1),
                          ("limit",64,LIMIT),("context",4096,262144 if spec["id"]=="flint" else 32768),
                          ("threads",0,20)):
        if not low<=cfg[name]<=high:
            raise ValueError(f"Out of range: {name}. Reset this model’s settings.")
    if cfg["limit"] >= cfg["context"]:
        raise ValueError("Reply length must be smaller than the context.")
    for field,allowed in (("profile",("prefill","stock","decode")),("flash",("auto","on","off")),
                         ("cache",("f16","q8_0")),("effort",("low","medium","high","xhigh")),
                         ("kv",(0,4,8)),("batch",(256,512,1024,2048,4096))):
        if cfg[field] not in allowed:
            raise ValueError(f"Invalid {field} option.")
    return cfg


def event(kind, text=""):
    print(json.dumps({"kind":kind, "text":text},ensure_ascii=False),file=OUT,flush=True)


def busy(port):
    with socket.socket() as s:
        s.settimeout(.5)
        return s.connect_ex((HOST,port)) == 0


def kill_group(child):
    # Each foreground server owns a new session. Never signal a pre-existing listener.
    try:
        os.killpg(child.pid,signal.SIGTERM)
        try:
            child.wait(8)
        except subprocess.TimeoutExpired:
            os.killpg(child.pid, signal.SIGKILL)
            child.wait(5)
        # Some servers have a separate inference process which outlives the parent.
        for _ in range(25):
            os.killpg(child.pid,0)
            time.sleep(.1)
        os.killpg(child.pid,signal.SIGKILL)
    except ProcessLookupError:
        child.wait(timeout=3)


class Server:
    def __init__(self, spec):
        self.spec = spec
        self.name = spec["id"]
        self.port = spec["port"]
        self.child = None
        self.headers = {"Content-Type":"application/json"}
        self.log = tempfile.TemporaryFile()
        self.rec = ROOT / "Flint/rec"
        self.cfg = spec["settings"]

    def close(self):
        if self.child:
            kill_group(self.child)
            for _ in range(40):
                if not busy(self.port):
                    break
                time.sleep(.15)
        self.log.close()

    def check(self):
        if self.child.poll() is not None:
            self.log.seek(0,2)
            self.log.seek(max(0,self.log.tell()-2400))
            lines = self.log.read().decode(errors="replace").strip().splitlines()
            last = next((x for x in reversed(lines) if re.search("failed|invalid|error|cannot",x,re.I)), "")
            raise RuntimeError(f'{self.spec["engine"]} exited ({self.child.returncode}). ' + last[-320:])

    @contextlib.contextmanager
    def request(self,path,body=None,timeout=240):
        self.check()
        conn = http.client.HTTPConnection(HOST,self.port,timeout=timeout)
        try:
            conn.request("POST" if body is not None else "GET",path,
                         None if body is None else json.dumps(body).encode(),self.headers)
            reply = conn.getresponse()
            if reply.status != 200:
                error = reply.read(360).decode(errors="replace")
                raise RuntimeError(f"{self.spec['engine']} HTTP {reply.status} {error}")
            yield reply
        finally:
            conn.close()

    def load(self):
        env = dict(os.environ)
        for var in ("DYLD_LIBRARY_PATH","PYTHONPATH","PYTHONHOME","QWEN4_CONTEXT","QWEN4_PORT"):
            env.pop(var,None)
        cfg = self.cfg
        binary = self.spec.get("binary")
        if self.name == "flint":
            env["FLINT_RUNTIME"] = cfg["profile"]
            if binary:
                self.rec = binary
                env["XDG_DATA_HOME"] = str(ROOT/"Flint/data")
                env.pop("FLINT_WORKSPACE_PROFILE",None)
            paths = ROOT / "Flint/data/rec/runtimes"
            if not binary and cfg["profile"]!="stock" and not any(paths.glob("*/python/lib/python*/site-packages/flint_workspace.pth")):
                raise RuntimeError("The selective prefill hook is missing. See Flint/runtime-profiles/README.md.")
            cmd = [self.rec, "serve", "--context", str(cfg["context"])]
        elif self.name == "inkling":
            env.update(OLLAMA_HOST=f"{HOST}:{self.port}", OLLAMA_MODELS=str(ROOT / self.spec["path"]),
                       OLLAMA_CONTEXT_LENGTH=str(cfg["context"]),OLLAMA_NUM_PARALLEL="1",OLLAMA_MAX_LOADED_MODELS="1",
                       OLLAMA_NO_CLOUD="1",OLLAMA_NOPRUNE="1",OLLAMA_KEEP_ALIVE="-1")
            cmd = [binary or ROOT / "Inkling/runtime/Ollama.app/Contents/Resources/ollama","serve"]
        else:
            env["QWEN4_CONTEXT"]=str(cfg["context"])
            launcher=ROOT/"Qwen/qwen4"
            if binary:
                launcher=manage.version_path("llama",cfg["version"])/"qwen4"
                env["LOCAL_LLAMA_BIN"]=str(binary.parent)
            cmd=[launcher,"--flash-attn",cfg["flash"],"--cache-type-k",cfg["cache"],"--cache-type-v",cfg["cache"]]
            if cfg["threads"]:
                cmd+=["--threads",str(cfg["threads"])]
        # If the window closes during spawn, finish recording the owned process
        # before the shutdown handler runs. No blocked signal mask in the child.
        interrupted = []
        handler = signal.signal(signal.SIGTERM,lambda *_: interrupted.append(True))
        try:
            self.child = subprocess.Popen(cmd,env=env,cwd=cmd[0].parent,start_new_session=True,
                                          stdin=subprocess.DEVNULL,stdout=self.log,stderr=subprocess.STDOUT)
        finally:
            signal.signal(signal.SIGTERM,handler)
        if interrupted:
            raise SystemExit(0)
        deadline = time.monotonic()+210
        last = ""
        while time.monotonic() < deadline:
            self.check()
            if busy(self.port):
                if self.name == "flint" and "Authorization" not in self.headers:
                    key = subprocess.check_output([self.rec,"auth","token"],env=env,timeout=10,
                                                  stderr=subprocess.DEVNULL,text=True).strip()
                    self.headers["Authorization"] = "Bearer "+key
                try:
                    endpoint = "/api/version" if self.name == "inkling" else "/health"
                    with self.request(endpoint,timeout=3) as r:
                        status = json.load(r)
                    if status.get("status") in ("ok","ready") or status.get("version"):
                        break
                except (OSError,RuntimeError,http.client.HTTPException) as e:
                    last = str(e)
            time.sleep(.35)
        else:
            raise RuntimeError("Timed out loading the model. "+last)
        with self.request("/v1/models",timeout=8) as reply:
            if self.spec["api"] not in [d["id"] for d in json.load(reply)["data"]]:
                raise RuntimeError("The engine did not register the expected model.")
        if self.name == "inkling":
            with self.request("/api/generate",{"model":self.spec["api"],"stream":False,"keep_alive":-1}) as reply:
                if not json.load(reply).get("done"):
                    raise RuntimeError("Ollama did not confirm the model was loaded.")

    def generate(self,messages,limit):
        body = {"model":self.spec["api"],"messages":messages,"stream":True,"max_tokens":limit}
        cfg=self.cfg
        sampling={}
        if cfg["custom"]:
            sampling.update(temperature=cfg["temp"],top_p=cfg["topP"],top_k=cfg["topK"])
        if cfg["seed"]>=0:
            sampling["seed"]=cfg["seed"]
        if self.name == "inkling":
            native={"messages":messages,"model":self.spec["api"],"stream":True,"keep_alive":-1,
                    "options":dict(sampling,num_predict=limit,num_ctx=cfg["context"])}
            with self.request("/api/chat",native) as response:
                for raw in response:
                    obj=json.loads(raw)
                    if obj.get("error"):
                        raise RuntimeError(str(obj["error"])[:300])
                    if part:=obj.get("message",{}).get("content"):
                        yield part
                    if obj.get("done"):
                        if obj.get("done_reason")=="length":
                            event("limit")
                        return
                raise RuntimeError("Ollama closed the response early.")
        body.update(sampling)
        if self.name == "qwen4":
            body["chat_template_kwargs"] = {"enable_thinking":False}
        with self.request("/v1/chat/completions",body) as response:
            for raw in response:
                if not raw.startswith(b"data:"):
                    continue
                data = raw[5:].strip()
                if data == b"[DONE]":
                    return
                obj = json.loads(data)
                if "error" in obj:
                    raise RuntimeError(str(obj["error"])[:360])
                for choice in obj.get("choices",[]):
                    delta = choice.get("delta",{})
                    if delta.get("content"):
                        yield delta["content"]
                    if choice.get("finish_reason") == "length":
                        event("limit")
            raise RuntimeError("The engine closed the response early.")


def muse_visible(pieces):
    """Buffer split delimiters. Only emit messages addressed to the user."""
    buf, visible, header = "", False, True
    markers = ("<|eom|>","<|eot|>","<|end_of_text|>","<|start|>")
    for piece in pieces:
        buf += piece
        while buf:
            if header:
                head,sep,rest = buf.partition("<|message|>")
                if not sep:
                    break
                recipient = re.search(r"\bto=([^\s<]+)",head)
                visible = not recipient or recipient[1] in ("user","commentary")
                buf,header = rest,False
            else:
                end = min((buf.find(s) for s in markers if s in buf),default=-1)
                if end < 0:
                    n = max((i for m in markers for i in range(1,len(m)) if buf.endswith(m[:i])),default=0)
                    if visible and len(buf)>n:
                        yield buf[:len(buf)-n]
                    buf = buf[len(buf)-n:]
                    break
                if visible and end:
                    yield buf[:end]
                marker = next(s for s in markers if buf.startswith(s,end))
                buf,header = buf[end+len(marker):],True


class MLX:
    def __init__(self,spec):
        self.spec = spec
        self.muse = spec["id"] == "muse"
        self.cfg = spec["settings"]
        self.draft_args = {}

    def load(self):
        path = str(ROOT / self.spec["path"])
        if self.muse:
            from mlx_vlm import load
            from mlx_vlm.speculative.drafters import load_drafter,validate_drafter_compatibility
            self.model,self.tokenizer = load(path)
            if self.cfg["helper"]:
                draft,kind = load_drafter(str(ROOT/self.spec["helper"]))
                validate_drafter_compatibility(self.model,draft,kind)
                self.draft_args = dict(draft_model=draft,draft_kind=kind)
        else:
            from mlx_lm import load
            self.model,self.tokenizer = load(path)

    def close(self):
        pass  # Exiting this worker releases all Metal allocations.

    def generate(self,messages,limit):
        cfg = self.cfg
        if cfg["seed"]>=0:
            import mlx.core as mx
            mx.random.seed(cfg["seed"])
        prompt = self.tokenizer.apply_chat_template(messages,tokenize=False,add_generation_prompt=True,
                                                     enable_thinking=False,reasoning_effort=cfg["effort"])
        tok = getattr(self.tokenizer,"tokenizer",self.tokenizer)
        if len(tok.encode(prompt,add_special_tokens=False))+limit>cfg["context"]:
            raise ValueError("This conversation is near the selected context limit. Start a new chat.")
        if self.muse:
            from mlx_vlm import stream_generate
            options = dict(temperature=0.)
            if cfg["custom"]:
                options.update(temperature=cfg["temp"],top_p=cfg["topP"],top_k=cfg["topK"])
            stream = stream_generate(self.model,self.tokenizer,prompt,max_tokens=limit,
                                     **options,**self.draft_args,skip_special_tokens=False)
        else:
            from mlx_lm import stream_generate
            from mlx_lm.sample_utils import make_sampler
            sampler = make_sampler(temp=cfg["temp"],top_p=cfg["topP"],top_k=cfg["topK"]) if cfg["custom"] else make_sampler(temp=.65,top_p=.95,top_k=40)
            stream = stream_generate(self.model,self.tokenizer,prompt,max_tokens=limit,sampler=sampler,
                                     prefill_step_size=cfg["batch"],kv_bits=cfg["kv"] or None)
        def pieces():
            last = None
            for last in stream:
                yield last.text
            if last and last.generation_tokens >= limit:
                event("limit")
        yield from (muse_visible(pieces()) if self.muse else pieces())


def receive(inbox):
    for line in sys.stdin:
        inbox.put(line)
    # Includes abnormal app exit. Interrupt even if the engine is mid-response.
    os.kill(os.getpid(),signal.SIGTERM)


def run(spec):
    os.environ.update(HF_HUB_OFFLINE="1",HF_HUB_DISABLE_TELEMETRY="1",TOKENIZERS_PARALLELISM="false")
    cfg=settings(spec,json.loads(sys.argv[2]) if len(sys.argv)>2 else {})
    spec["settings"]=cfg
    if cfg["version"]!="original":
        family={"flint":"rec","inkling":"ollama","qwen4":"llama"}.get(spec["id"],"mlx")
        binary=manage.installed(family,cfg["version"])
        spec["binary"]=binary
        if family=="mlx" and Path(sys.prefix)!=binary.parent.parent:
            env=dict(os.environ)
            env.pop("DYLD_LIBRARY_PATH",None)
            env["LOCAL_MLX_SWITCH"]="1"
            if os.environ.get("LOCAL_MLX_SWITCH"):
                raise RuntimeError("Cannot activate MLX environment.")
            os.execve(binary,[str(binary),"-I","-u",*sys.argv],env)
    sys.stdout=sys.stderr
    os.umask(0o077)
    lock = (SUPPORT / ".worker.lock").open("a")
    try:
        fcntl.flock(lock,fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise RuntimeError("Another Local Models window is still running a model.")
    for other in MODELS.values():
        if "port" in other and busy(other["port"]):
            raise RuntimeError(f"Port {other['port']} is in use. Stop the existing {other['name']} server before loading here.")
    for item in ["path","helper"]:
        if item=="helper" and not cfg["helper"]:
            continue
        if item in spec and not (ROOT/spec[item]).is_dir():
            raise FileNotFoundError(f"Missing folder: {ROOT/spec[item]}")
    engine = Server(spec) if "port" in spec else MLX(spec)
    inbox = queue.Queue()
    def stop(*_):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM,stop)
    try:
        threading.Thread(target=receive,args=(inbox,),daemon=True).start()
        engine.load()
        event("ready")
        while True:
            try:
                req = json.loads(inbox.get(timeout=1))
            except queue.Empty:
                if isinstance(engine,Server):
                    engine.check()
                continue
            if req.get("stop"):
                return
            try:
                visible = False
                for part in engine.generate(req["messages"],max(1,min(cfg["limit"],int(req.get("limit",cfg["limit"]))))):
                    if part:
                        event("delta",part)
                        visible = visible or bool(part.strip())
                if not visible:
                    raise RuntimeError("The model returned no answer. Try a shorter prompt or start a new chat.")
                event("done")
            except Exception as e:
                event("error",str(e)[:500])
    finally:
        signal.signal(signal.SIGTERM,signal.SIG_IGN)
        engine.close()
        lock.close()


if __name__ == "__main__":
    try:
        run(MODELS[sys.argv[1]])
    except Exception as e:
        event("fatal",str(e)[:500])
        sys.exit(1)
