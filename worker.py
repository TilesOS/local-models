"""One model per worker. JSON lines over private pipes, no web UI or shared daemon."""
import contextlib
import ctypes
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
from types import SimpleNamespace

ROOT = Path.home() / "Documents/Agents"
SUPPORT = ROOT / "Local Models"
OUT = sys.stdout
OUT_LOCK = threading.Lock()
LIMIT = 8192
HOST = "127.0.0.1"
# The helper is part of a signed macOS app. Never cache imports inside its bundle.
sys.dont_write_bytecode = True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import catalog
import manage

MODELS = catalog.models()
# Fixed once a model is in memory. Everything else can change between replies.
LOADED = {"rec":("context","profile"),"ollama":("context",),"llama":("context","flash","cache","threads","helper"),"mlx":("helper",)}


def settings(spec, values):
    longest = spec.get("contextMax",32768)
    cfg = dict(context=min(32768,longest),limit=4096,profile="prefill",
               custom=False,temp=0.65,topP=0.95,topK=40,seed=-1,helper=True,effort="low",thinking=False,
               batch=512,kv=0,flash="auto",cache="f16",threads=0,version="original")
    cfg.update(spec.get("defaults",{}))
    cfg.update(values)
    for name,low,high in (("temp",0,2),("topP",0.01,1),("topK",1,200),("seed",-1,2**31-1),
                          ("limit",64,LIMIT),("context",4096,longest),("threads",0,20)):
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


def event(kind, text="", **extra):
    line = json.dumps({"kind":kind, "text":text, **extra},ensure_ascii=False)
    with OUT_LOCK:
        print(line,file=OUT,flush=True)


class Cancelled(Exception):
    """The user pressed Stop. The model stays loaded."""


class Control:
    """Carries Stop from the input thread to whichever engine is replying."""
    def __init__(self):
        self.lock = threading.Lock()
        self.current = 0
        self.cancelled = -1
        self.sock = None
        self.gone = None

    @property
    def stopped(self):
        return self.gone.is_set() if self.gone else self.cancelled >= self.current

    def check(self):
        if self.stopped:
            raise Cancelled()

    def begin(self, number, gone=None):
        """`gone` is set when Pi hangs up. Such a reply isn't the app's to stop."""
        with self.lock:
            self.current,self.sock,self.gone = number,None,gone

    def attach(self, sock):
        with self.lock:
            self.sock = sock
        self.check()

    def cancel(self, number):
        with self.lock:
            self.cancelled = max(self.cancelled,number)
            sock = self.sock if self.stopped else None
        if sock:
            # Wakes a blocked read, and tells the server to stop generating.
            with contextlib.suppress(OSError):
                sock.shutdown(socket.SHUT_RDWR)


CONTROL = Control()


class Usage(ctypes.Structure):
    # rusage_info_v2 from <sys/resource.h>
    _fields_ = [("uuid",ctypes.c_uint8*16)]+[(n,ctypes.c_uint64) for n in (
        "user","system","idle","interrupt","pageins","wired","resident","footprint","start","exit",
        "cuser","csystem","cidle","cinterrupt","cpageins","celapsed","read","written")]


def memory():
    """Bytes held by this worker and any server it started. Mapped weights count while resident."""
    lib = ctypes.CDLL("/usr/lib/libproc.dylib")
    total,waiting,seen = 0,[os.getpid()],set()
    while waiting:
        pid = waiting.pop()
        if pid in seen:
            continue
        seen.add(pid)
        info,children = Usage(),(ctypes.c_int*256)()
        if lib.proc_pid_rusage(pid,2,ctypes.byref(info))==0:
            total += max(info.resident,info.footprint)
        waiting += children[:max(0,lib.proc_listchildpids(pid,children,ctypes.sizeof(children)))]
    return total


def watch_memory():
    last = 0
    while True:
        with contextlib.suppress(OSError,subprocess.SubprocessError,ValueError):
            now = memory()
            if abs(now-last)>max(last*.01,30_000_000):
                event("memory",bytes=now)
                last = now
        time.sleep(2.5)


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
        self.family = spec["family"]
        self.stats = {}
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
    def request(self,path,body=None,timeout=240,control=False):
        self.check()
        conn = http.client.HTTPConnection(HOST,self.port,timeout=timeout)
        reply = None
        try:
            conn.connect()
            if control:
                CONTROL.attach(conn.sock)
            conn.request("POST" if body is not None else "GET",path,
                         None if body is None else json.dumps(body).encode(),self.headers)
            reply = conn.getresponse()
            if reply.status != 200:
                error = reply.read(360).decode(errors="replace")
                raise RuntimeError(f"{self.spec['engine']} HTTP {reply.status} {error}")
            yield reply
        except (OSError,http.client.HTTPException):
            if control:
                CONTROL.check()
            raise
        finally:
            # The reply keeps its own handle on the socket.
            if reply:
                reply.close()
            conn.close()

    def load(self):
        env = dict(os.environ)
        for var in ("DYLD_LIBRARY_PATH","PYTHONPATH","PYTHONHOME","QWEN4_CONTEXT","QWEN4_PORT"):
            env.pop(var,None)
        cfg = self.cfg
        binary = self.spec.get("binary")
        if self.family == "rec":
            env["FLINT_RUNTIME"] = cfg["profile"]
            if binary:
                self.rec = binary
                env["XDG_DATA_HOME"] = str(ROOT/"Flint/data")
                env.pop("FLINT_WORKSPACE_PROFILE",None)
            paths = ROOT / "Flint/data/rec/runtimes"
            if not binary and cfg["profile"]!="stock" and not any(paths.glob("*/python/lib/python*/site-packages/flint_workspace.pth")):
                raise RuntimeError("The selective prefill hook is missing. See Flint/runtime-profiles/README.md.")
            cmd = [self.rec, "serve", "--context", str(cfg["context"])]
        elif self.family == "ollama":
            env.update(OLLAMA_HOST=f"{HOST}:{self.port}", OLLAMA_MODELS=str(ROOT / self.spec["path"]),
                       OLLAMA_CONTEXT_LENGTH=str(cfg["context"]),OLLAMA_NUM_PARALLEL="1",OLLAMA_MAX_LOADED_MODELS="1",
                       OLLAMA_NO_CLOUD="1",OLLAMA_NOPRUNE="1",OLLAMA_KEEP_ALIVE="-1")
            cmd = [binary or ROOT / "Inkling/runtime/Ollama.app/Contents/Resources/ollama","serve"]
        else:
            env["QWEN4_CONTEXT"]=str(cfg["context"])
            cache=["--flash-attn",cfg["flash"],"--cache-type-k",cfg["cache"],"--cache-type-v",cfg["cache"],"--ubatch-size","2048"]
            if cfg["version"]=="original":
                # Guesses the next words from repeats in the chat, and from the model's own helper when it has one.
                guess="ngram-simple"
                if "helper" in self.spec and cfg["helper"]:
                    guess+=",draft-mtp"
                    cache+=["--spec-draft-n-max","3","--model-draft",ROOT/self.spec["helper"]]
                cache+=["--spec-type",guess]
            if "launcher" in self.spec:
                launcher=ROOT/self.spec["launcher"]
                if binary:
                    launcher=manage.version_path("llama",cfg["version"])/"qwen4"
                    env["LOCAL_LLAMA_BIN"]=str(binary.parent)
                cmd=[launcher,*cache]
            else:
                server=binary or ROOT/"Qwen/runtime"/("llama-"+manage.BASE["llama"])/"llama-server"
                origin=f"http://{HOST}:{self.port},http://localhost:{self.port}"
                cmd=[server,"--model",ROOT/self.spec["path"],"--alias",self.spec["api"],"--host",HOST,"--port",str(self.port),
                     "--cors-origins",origin,"--ctx-size",str(cfg["context"]),"--parallel","1","--n-gpu-layers","all",*cache]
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
                if self.family == "rec" and "Authorization" not in self.headers:
                    key = subprocess.check_output([self.rec,"auth","token"],env=env,timeout=10,
                                                  stderr=subprocess.DEVNULL,text=True).strip()
                    self.headers["Authorization"] = "Bearer "+key
                try:
                    endpoint = "/api/version" if self.family == "ollama" else "/health"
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
        if self.family == "ollama":
            with self.request("/api/generate",{"model":self.spec["api"],"stream":False,"keep_alive":-1}) as reply:
                if not json.load(reply).get("done"):
                    raise RuntimeError("Ollama did not confirm the model was loaded.")

    def generate(self,messages,cfg):
        """Yield (kind, text) pairs. Token counts land in self.stats."""
        self.stats = {}
        limit = cfg["limit"]
        sampling={}
        if cfg["custom"]:
            sampling.update(temperature=cfg["temp"],top_p=cfg["topP"],top_k=cfg["topK"])
        if cfg["seed"]>=0:
            sampling["seed"]=cfg["seed"]
        toggle = self.spec.get("thinking")=="toggle"
        if self.family == "ollama":
            native={"messages":messages,"model":self.spec["api"],"stream":True,"keep_alive":-1,
                    "options":dict(sampling,num_predict=limit,num_ctx=cfg["context"])}
            if toggle:
                native["think"]=cfg["thinking"]
            with self.request("/api/chat",native,900,True) as response:
                for raw in response:
                    obj=json.loads(raw)
                    if obj.get("error"):
                        raise RuntimeError(str(obj["error"])[:300])
                    message=obj.get("message",{})
                    if message.get("thinking"):
                        yield "thought",message["thinking"]
                    if message.get("content"):
                        yield "delta",message["content"]
                    if obj.get("done"):
                        spent=obj.get("eval_duration") or 0
                        self.stats=dict(prompt=obj.get("prompt_eval_count"),output=obj.get("eval_count"),
                                        tps=obj["eval_count"]/spent*1e9 if spent and obj.get("eval_count") else None,
                                        reason=obj.get("done_reason"))
                        return
            CONTROL.check()
            raise RuntimeError("Ollama closed the response early.")
        body={"model":self.spec["api"],"messages":messages,"stream":True,"max_tokens":limit,
              "stream_options":{"include_usage":True},**sampling}
        if self.family == "llama" and toggle:
            body["chat_template_kwargs"] = {"enable_thinking":cfg["thinking"]}
        with self.request("/v1/chat/completions",body,900,True) as response:
            for raw in response:
                if not raw.startswith(b"data:"):
                    continue
                data = raw[5:].strip()
                if data == b"[DONE]":
                    return
                obj = json.loads(data)
                if "error" in obj:
                    raise RuntimeError(str(obj["error"])[:360])
                if usage:=obj.get("usage"):
                    self.stats.update(prompt=usage.get("prompt_tokens"),output=usage.get("completion_tokens"))
                if timing:=obj.get("timings"):
                    self.stats["tps"]=timing.get("predicted_per_second")
                for choice in obj.get("choices",[]):
                    delta = choice.get("delta",{})
                    if thought:=delta.get("reasoning_content") or delta.get("reasoning"):
                        yield "thought",thought
                    if delta.get("content"):
                        yield "delta",delta["content"]
                    if choice.get("finish_reason"):
                        self.stats["reason"]=choice["finish_reason"]
        CONTROL.check()
        raise RuntimeError("The engine closed the response early.")


def held(buf, markers):
    """How many trailing characters could be the start of a marker."""
    return max((i for m in markers for i in range(1,len(m)) if buf.endswith(m[:i])),default=0)


def muse_channels(pieces, tools=False):
    """Muse addresses each message. Those for the user are the answer, those to a tool are calls, the rest is thinking."""
    buf, kind, header = "", "thought", True
    markers = ("<|eom|>","<|eot|>","<|end_of_text|>","<|start|>")
    for piece in pieces:
        buf += piece
        while buf:
            if header:
                head,sep,rest = buf.partition("<|message|>")
                if not sep:
                    break
                recipient = re.search(r"\bto=([^\s<]+)",head)
                kind = "delta" if not recipient or recipient[1] in ("user","commentary") else "thought"
                if tools and recipient and recipient[1] not in ("user","commentary","self"):
                    yield "call",recipient[1]
                    kind = "arguments"
                buf,header = rest,False
            else:
                end = min((buf.find(s) for s in markers if s in buf),default=-1)
                if end < 0:
                    n = held(buf,markers)
                    if len(buf)>n:
                        yield kind,buf[:len(buf)-n]
                    buf = buf[len(buf)-n:]
                    break
                if end:
                    yield kind,buf[:end]
                marker = next(s for s in markers if buf.startswith(s,end))
                buf,header = buf[end+len(marker):],True


def split_thinking(pieces, start, end, inside):
    """Separate a leading thinking block. A tag quoted later in the answer is left alone."""
    buf, opening = "", not inside
    for piece in pieces:
        buf += piece
        if opening:
            text = buf.lstrip()
            if start and text.startswith(start):
                buf,inside,opening = text[len(start):],True,False
            elif start and start.startswith(text):
                continue
            else:
                opening = False
        if inside:
            head,sep,rest = buf.partition(end)
            if not sep:
                n = held(buf,(end,))
                if len(buf)>n:
                    yield "thought",buf[:len(buf)-n]
                buf = buf[len(buf)-n:]
                continue
            if head:
                yield "thought",head
            buf,inside = rest,False
        if buf:
            yield "delta",buf
            buf = ""
    if buf:
        yield ("thought" if inside else "delta"),buf


class MLX:
    def __init__(self,spec):
        self.spec = spec
        self.vision = spec.get("runner") == "mlx_vlm"
        self.cfg = spec["settings"]
        self.draft_args = {}
        self.stats = {}
        self.recall = None
        self.marks = None

    def shorten(self,draft):
        """These helpers look back a fixed distance, but the engine saves five layers of notes on the whole prompt for
        them. In a long chat that is several gigabytes. Keep only the part a helper can see."""
        with contextlib.suppress(Exception):
            window = draft.config.sliding_window
            if not window or set(draft.config.layer_types)!={"sliding_attention"}:
                return
            from mlx_vlm.speculative.utils import SpeculativePrefill
            whole = SpeculativePrefill.append
            def append(prefill,output):
                whole(prefill,output)
                while sum(c[0].shape[1] for c in prefill.chunks[1:])>=window:
                    prefill.chunks.pop(0)
            SpeculativePrefill.append = append

    def quicken(self,draft):
        """Make a DFlash helper worth using on a Mac. The model still checks every word, so its answers don't suffer."""
        import mlx.core as mx
        import mlx.nn as nn
        # At full size each guess costs more than the words it saves.
        nn.quantize(draft,group_size=64,bits=4)
        mx.eval(draft.parameters())
        # Lets go of the full-size copy.
        mx.clear_cache()
        self.shorten(draft)
        if self.cfg["version"]=="original":
            # By default Qwen guesses are checked one word at a time, to match plain replies to the last bit.
            # Checking them together takes a quarter of the time and rounds the way reading a prompt does.
            from mlx_vlm.speculative import dflash
            dflash._dflash_verify = lambda lm,words,cache,layers: dflash.verify_forward(lm,words,cache,capture_layer_ids=layers)

    def load(self):
        path = str(ROOT / self.spec["path"])
        if self.vision:
            from mlx_vlm import load
            self.model,self.tokenizer = load(path)
            if "helper" in self.spec and self.cfg["helper"]:
                from mlx_vlm.speculative.drafters import load_drafter,validate_drafter_compatibility
                draft,kind = load_drafter(str(ROOT/self.spec["helper"]))
                validate_drafter_compatibility(self.model,draft,kind)
                self.draft_args = dict(draft_model=draft,draft_kind=kind)
                if kind=="dflash":
                    self.quicken(draft)
            # Reads the thinking markers from the template, which mlx_vlm leaves out.
            with contextlib.suppress(Exception):
                from mlx_lm.tokenizer_utils import TokenizerWrapper
                self.marks = TokenizerWrapper(getattr(self.tokenizer,"tokenizer",self.tokenizer))
        else:
            from mlx_lm import load
            self.model,self.tokenizer = load(path)
        # An engine version that works differently still replies, it just reads every chat from the start.
        with contextlib.suppress(Exception):
            import recall
            if self.vision:
                import inspect
                from mlx_vlm.generate import generate_step
                from mlx_vlm.models.cache import make_prompt_cache
                from mlx_vlm.tokenizer_utils import make_streaming_detokenizer
                inspect.signature(generate_step).parameters["prompt_cache_checkpoint_lengths"]
                self.recall = recall.Recall(lambda: make_prompt_cache(self.model.language_model))
            else:
                from mlx_lm.models.cache import make_prompt_cache
                self.recall = recall.Recall(lambda: make_prompt_cache(self.model))

    def close(self):
        pass  # Exiting this worker releases all Metal allocations.

    def resume(self,ids,messages,render,cfg):
        """Find what the model already knows of this chat. Returns that length, and where the newest question ends."""
        import recall
        _,known = self.recall.start(ids,(cfg["kv"],))
        # The next request repeats this one up to here, whatever the reply turns out to be.
        after = render(messages+[{"role":"assistant","content":"x"},{"role":"user","content":"x"}])
        tok = getattr(self.tokenizer,"tokenizer",self.tokenizer)
        return known,min(recall.shared(ids,tok.encode(after,add_special_tokens=False)),len(ids)-1)

    def text_stream(self,ids,known,end,cfg,sampler,progress):
        import mlx.core as mx
        from mlx_lm.generate import generate_step,generation_stream,stream_generate,wired_limit
        cache = self.recall.cache
        shared = dict(prompt_cache=cache,prefill_step_size=cfg["batch"],kv_bits=cfg["kv"] or None)
        if end>known:
            with wired_limit(self.model,[generation_stream]):
                for _ in generate_step(mx.array(ids[known:end]),self.model,max_tokens=0,**shared,
                                       prompt_progress_callback=lambda done,_: progress(known+done,len(ids))):
                    pass
            self.recall.save(ids[:end])
            known = end
        yield from stream_generate(self.model,self.tokenizer,ids[known:],max_tokens=cfg["limit"],sampler=sampler,**shared,
                                   prompt_progress_callback=lambda done,_: progress(known+done,len(ids)))

    def vision_stream(self,ids,known,end,cfg,choice,progress):
        """What mlx_vlm's stream_generate does for text, plus a pause to save the chat. The draft helper needs the
        whole question in the same call, so it can't be read ahead the way text_stream does."""
        import mlx.core as mx
        from mlx_vlm.generate import generate_step
        from mlx_vlm.generate.common import generation_stream,wired_limit
        from mlx_vlm.tokenizer_utils import make_streaming_detokenizer
        extra = {}
        if known:
            # Without this Qwen numbers the new words from zero instead of carrying on.
            from mlx_vlm.generate.dispatch import _prime_cached_prefix_rope_state as place
            if not place(self.model,mx.array(ids)[None],None,extra):
                self.recall.clear()
                self.recall.start(ids,(cfg["kv"],))
                known,extra = 0,{}
        self.known = known
        def reached(done,cache):
            if known+done==end:
                self.recall.save(ids[:end],whole=True)
            progress(known+done,len(ids))
        stops = {*range(cfg["batch"],len(ids)-known,cfg["batch"]),end-known}
        steps = generate_step(mx.array(ids[known:])[None],self.model,None,None,max_tokens=cfg["limit"],prompt_cache=self.recall.cache,
                              prefill_step_size=cfg["batch"],prompt_cache_checkpoint=reached,prompt_cache_checkpoint_lengths=sorted(stops),
                              kv_bits=cfg["kv"] or None,**choice,**({} if cfg["kv"] else self.draft_args),**extra)
        words = make_streaming_detokenizer(self.tokenizer)
        tok = getattr(self.tokenizer,"tokenizer",self.tokenizer)
        progress(known,len(ids))
        count,begun = 0,None
        with wired_limit(self.model,[generation_stream]):
            try:
                for token,odds in steps:
                    begun = begun or time.perf_counter()
                    count += 1
                    if count%64==0:
                        mx.clear_cache()  # Guessing leaves a lot of spare memory behind.
                    ended = tok.stopping_criteria(token)
                    if ended:
                        words.finalize()
                    else:
                        words.add_token(token)
                    yield SimpleNamespace(text=words.last_segment,token=token,logprobs=odds,generation_tokens=count,
                                          generation_tps=count/max(time.perf_counter()-begun,1e-6))
                    if ended:
                        return
                words.finalize()
                yield SimpleNamespace(text=words.last_segment,token=token,logprobs=None,generation_tokens=count,
                                      generation_tps=count/max(time.perf_counter()-begun,1e-6))
            finally:
                steps.close()

    def generate(self,messages,cfg,tools=None):
        self.stats = {}
        limit = cfg["limit"]
        if cfg["seed"]>=0:
            import mlx.core as mx
            mx.random.seed(cfg["seed"])
        # Always-on models read only the effort. The rest get an explicit switch.
        options = {} if self.spec.get("thinking")=="none" else {"enable_thinking":cfg["thinking"]}
        if cfg["effort"] in self.spec.get("efforts",()):
            options["reasoning_effort"] = cfg["effort"]
        if tools:
            options["tools"] = tools
        def render(messages):
            return self.tokenizer.apply_chat_template(messages,tokenize=False,add_generation_prompt=True,**options)
        prompt = render(messages)
        tok = getattr(self.tokenizer,"tokenizer",self.tokenizer)
        ids = tok.encode(prompt,add_special_tokens=False)
        size = len(ids)
        if cfg.get("fit"):
            # Pi shortens the conversation itself when it sees this wording.
            if size+1024>cfg["context"]:
                raise ValueError(f"This request ({size} tokens) exceeds the context window of {cfg['context']} tokens.")
            limit = min(limit,cfg["context"]-size)
            cfg = dict(cfg,limit=limit)
        if size+limit>cfg["context"]:
            raise ValueError("This conversation is near the selected context limit. Start a new chat, or choose a longer context in the model’s settings.")
        # What a model gets with Customize sampling off. Muse decodes greedily.
        sampling = cfg if cfg["custom"] else {"temp":.65,"topP":.95,"topK":40,**self.spec.get("sampling",{})}
        def progress(done,total):
            CONTROL.check()
            if total>cfg["batch"] and done<total:
                event("progress",prefill=done/total)
        known,end = 0,0
        if self.recall:
            try:
                known,end = self.resume(ids,messages,render,cfg)
                self.known = known
            except Exception as e:
                known = 0
                print("Reading the chat from the start:",repr(e),file=sys.stderr)
                self.recall = None
        if self.vision:
            from mlx_vlm import stream_generate
            choice = dict(temperature=0.)
            if sampling["temp"]>0:
                choice.update(temperature=sampling["temp"],top_p=sampling["topP"],top_k=int(sampling["topK"]))
            stream = self.vision_stream(ids,known,end,cfg,choice,progress) if self.recall else stream_generate(
                self.model,self.tokenizer,prompt,max_tokens=limit,**choice,**self.draft_args,skip_special_tokens=False)
        else:
            from mlx_lm import stream_generate
            from mlx_lm.sample_utils import make_sampler
            sampler = make_sampler(temp=sampling["temp"],top_p=sampling["topP"],top_k=int(sampling["topK"]))
            stream = self.text_stream(ids,known,end,cfg,sampler,progress) if self.recall else stream_generate(
                self.model,self.tokenizer,prompt,max_tokens=limit,sampler=sampler,
                prompt_progress_callback=progress,prefill_step_size=cfg["batch"],kv_bits=cfg["kv"] or None)
        def pieces():
            written = []
            try:
                for last in stream:
                    written.append(last.token)
                    CONTROL.check()
                    self.stats = dict(prompt=size,reused=self.known if self.recall else 0,output=last.generation_tokens,tps=last.generation_tps,
                                      reason="length" if last.generation_tokens>=limit else "stop")
                    if last.text:
                        yield last.text
            finally:
                stream.close()
                if self.recall and self.vision:
                    self.recall.drop()
                elif self.recall:
                    self.recall.finish(ids+written)
                import mlx.core as mx
                mx.clear_cache()
        if self.spec.get("channels")=="muse":
            yield from muse_channels(pieces(),bool(tools))
        else:
            marks = self.marks or self.tokenizer
            start = getattr(marks,"think_start",None) or "<think>"
            end = getattr(marks,"think_end",None) or "</think>"
            yield from split_thinking(pieces(),start,end,prompt.rstrip().endswith(start))


def answer(engine, req):
    """Run one request. Stop ends it early and keeps the model in memory."""
    spec = engine.spec
    values = {k:v for k,v in (req.get("options") or {}).items() if k not in LOADED[spec["family"]]+("version",)}
    if "limit" in req:
        values["limit"] = max(64,min(LIMIT,int(req["limit"])))
    cfg = settings(spec,{**engine.cfg,**values})
    begun = time.monotonic()
    first,shown,count,visible,reason = None,begun,0,False,None
    try:
        for kind,text in engine.generate(req["messages"],cfg):
            CONTROL.check()
            now = time.monotonic()
            first = first or now
            if kind=="delta" and not visible:
                text = text.lstrip("\n")  # Blank lines after thinking
            count += 1
            if text:
                event(kind,text)
            visible = visible or (kind=="delta" and bool(text.strip()))
            if now-shown>.4:
                shown = now
                done = engine.stats.get("output") or count
                event("progress",tokens=done,tps=engine.stats.get("tps") or (done/(now-first) if now>first else None))
    except Cancelled:
        reason = "cancelled"
    ended = time.monotonic()
    stats = {k:v for k,v in engine.stats.items() if v is not None}
    stats.setdefault("output",count)
    if not stats.get("tps") and first and ended-first>.05 and count>1:
        stats["tps"] = (stats["output"]-1)/(ended-first)
    reason = reason or stats.get("reason") or "stop"
    stats.update(reason=reason,seconds=ended-begun,first=(first or ended)-begun,context=cfg["context"])
    if not visible and reason!="cancelled":
        if reason=="length":
            raise RuntimeError("The model used the whole reply on thinking. Raise Maximum reply in its settings, or turn Thinking off.")
        raise RuntimeError("The model returned no answer. Try a shorter prompt or start a new chat.")
    event("done",stats=stats)


PI = {"context":65536,"limit":16384}
PI_BUSY = threading.Event()


def help_pi(engine, job):
    """Answer one request from Pi. It goes back over Pi's own connection, not to the app."""
    PI_BUSY.set()
    try:
        CONTROL.check()
        cfg = dict(engine.cfg,fit=True,context=PI["context"],limit=max(1,min(PI["limit"],int(job.limit or PI["limit"]))),seed=-1)
        if job.effort in engine.spec.get("efforts",()):
            cfg["effort"] = job.effort
        cfg.update({"custom":True,"temp":1.,"topP":.95,"topK":64,**job.sampling})
        for piece in engine.generate(job.messages,cfg,job.tools):
            CONTROL.check()
            job.out.put(piece)
        job.out.put(("done",engine.stats))
    except Cancelled:
        pass
    except Exception as e:
        job.out.put(("error",str(e)[:500]))
    finally:
        PI_BUSY.clear()


def receive(inbox):
    for line in sys.stdin:
        with contextlib.suppress(ValueError):
            req = json.loads(line)
            if "cancel" in req:
                CONTROL.cancel(int(req["cancel"]))
            elif "messages" in req and PI_BUSY.is_set():
                event("error","This model is working for Pi. Send again when it has finished.")
            else:
                inbox.put(req)
    # Includes abnormal app exit. Interrupt even if the engine is mid-response.
    os.kill(os.getpid(),signal.SIGTERM)


def run(spec):
    os.environ.update(HF_HUB_OFFLINE="1",HF_HUB_DISABLE_TELEMETRY="1",TOKENIZERS_PARALLELISM="false")
    cfg=settings(spec,json.loads(sys.argv[2]) if len(sys.argv)>2 else {})
    spec["settings"]=cfg
    if cfg["version"]!="original":
        family=spec["family"]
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
    if not (ROOT/spec["path"]).exists():
        raise FileNotFoundError(f"Can’t find {ROOT/spec['path']}")
    # A helper only adds speed, so the model runs without one.
    if "helper" in spec and not (ROOT/spec["helper"]).exists():
        del spec["helper"]
    engine = MLX(spec) if spec["family"]=="mlx" else Server(spec)
    inbox = queue.Queue()
    def stop(*_):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM,stop)
    try:
        threading.Thread(target=receive,args=(inbox,),daemon=True).start()
        engine.load()
        if spec.get("pi") and "port" in spec and isinstance(engine,MLX):
            import api
            key = api.key_and_config(SUPPORT/"pi"/spec["id"],spec["api"],spec["name"],spec["port"],PI["context"],PI["limit"])
            api.serve(spec["port"],spec["api"],key,inbox.put)
        event("ready")
        threading.Thread(target=watch_memory,daemon=True).start()
        number = 0
        while True:
            try:
                req = inbox.get(timeout=1)
            except queue.Empty:
                if isinstance(engine,Server):
                    engine.check()
                continue
            if not isinstance(req,dict):
                CONTROL.begin(number,req.gone)
                help_pi(engine,req)
                continue
            if req.get("stop"):
                return
            try:
                number = int(req.get("id",number+1))
                CONTROL.begin(number)
                answer(engine,req)
            except Exception as e:
                event("error",str(e)[:500])
    finally:
        signal.signal(signal.SIGTERM,signal.SIG_IGN)
        engine.close()
        lock.close()


if __name__ == "__main__":
    try:
        if sys.argv[1] not in MODELS:
            raise ValueError("This model isn’t in the list any more.")
        run(MODELS[sys.argv[1]])
    except Exception as e:
        event("fatal",str(e)[:500])
        sys.exit(1)
