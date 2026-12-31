"""A local OpenAI-style address for the model this worker holds, so Pi can use it.

Requests arrive on their own threads and wait in the worker's queue, because the model runs on the main one.
"""
import contextlib
import html
import hmac
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import json
import os
import queue
import re
import secrets
import select
import socket
import threading
import time
import uuid

BIGGEST = 64_000_000
INVOKE = re.compile(r'<atem:invoke\b[^>]*?\bname="([^"]+)"[^>]*>(.*)</atem:invoke>',re.S)
PARAMETER = re.compile(r'<atem:parameter\b[^>]*?\bname="([^"]+)"[^>]*>(.*?)</atem:parameter>(?=\s*(?:<atem:parameter\b|$))',re.S)


def value(text,schema):
    """Text parameters arrive as written, the rest as JSON. The tool's schema says which, so a JSON file stays text."""
    options = [schema,*schema.get("anyOf",[]),*schema.get("oneOf",[])]
    kinds = {k for o in options for k in (o.get("type") if isinstance(o.get("type"),list) else [o.get("type")])}
    if "null" in kinds and text.strip()=="null":
        return None
    if "string" in kinds:
        return text
    try:
        return json.loads(text)
    except ValueError:
        return text


def parse_call(text,tools):
    """The name and arguments in one of Muse's tool calls, or None when it was cut off."""
    found = INVOKE.search(text)
    if not found:
        return None
    name = html.unescape(found[1])
    names = [t["function"]["name"] for t in tools]
    if name not in names:
        # The examples Muse is shown are named tool.function, so it sometimes writes bash.exec for bash.
        name = next((part for part in name.split(".") if part in names),name)
    schema = next((t["function"].get("parameters") or {} for t in tools if t["function"]["name"]==name),{})
    fields = schema.get("properties") or {}
    return name,{html.unescape(k):value(v,fields.get(html.unescape(k)) or {}) for k,v in PARAMETER.findall(found[2])}


def plain(content):
    if isinstance(content,list):
        if any(p.get("type") not in ("text","input_text","output_text") for p in content):
            raise ValueError("This address accepts text only.")
        return "".join(p.get("text","") for p in content)
    return content or ""


def tidy(messages):
    """What chat templates expect: plain text, and tool arguments as an object."""
    out = []
    for m in messages:
        item = {k:v for k,v in m.items() if k in ("role","name","tool_call_id","reasoning_content") and v}
        item["content"] = plain(m.get("content"))
        if m.get("tool_calls"):
            item["tool_calls"] = []
            for call in m["tool_calls"]:
                given = call["function"].get("arguments") or {}
                given = json.loads(given) if isinstance(given,str) else given
                item["tool_calls"].append({"id":call.get("id"),"type":"function","function":{"name":call["function"]["name"],"arguments":given}})
        out.append(item)
    if not out:
        raise ValueError("The request has no messages.")
    return out


class Job:
    def __init__(self,body):
        self.messages = tidy(body.get("messages") or [])
        self.tools = [t for t in body.get("tools") or [] if t.get("type")=="function"] if body.get("tool_choice")!="none" else []
        self.limit = body.get("max_completion_tokens") or body.get("max_tokens")
        self.effort = body.get("reasoning_effort")
        self.sampling = {ours:body[theirs] for ours,theirs in (("temp","temperature"),("topP","top_p"),("topK","top_k")) if body.get(theirs) is not None}
        self.gone = threading.Event()
        self.out = queue.Queue()

    def reply(self):
        """Pieces of an OpenAI message as they are ready, None while waiting, then the reason it ended and the token counts."""
        calls,name,buf = 0,None,""
        def finish():
            nonlocal calls
            done = parse_call(buf,self.tools)
            if not done:
                return None
            calls += 1
            return {"tool_calls":[{"index":calls-1,"id":"call_"+uuid.uuid4().hex[:20],"type":"function",
                                   "function":{"name":done[0],"arguments":json.dumps(done[1],ensure_ascii=False)}}]}
        while True:
            try:
                kind,text = self.out.get(timeout=1)
            except queue.Empty:
                yield None
                continue
            if kind=="arguments":
                buf += text
                continue
            if name:
                piece = finish()
                name,buf = None,""
                if piece:
                    yield piece
            if kind=="call":
                name = text
            elif kind=="delta" and text:
                yield {"content":text}
            elif kind=="thought" and text:
                yield {"reasoning_content":text}
            elif kind=="error":
                raise RuntimeError(text)
            elif kind=="done":
                stats = text
                read,wrote = stats.get("prompt") or 0,stats.get("output") or 0
                yield {"finish":"length" if stats.get("reason")=="length" else "tool_calls" if calls else "stop",
                       "usage":{"prompt_tokens":read,"completion_tokens":wrote,"total_tokens":read+wrote,
                                "prompt_tokens_details":{"cached_tokens":stats.get("reused") or 0}}}
                return


def make_handler(name,key,submit):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        def log_message(self,*_):
            pass
        def send(self,status,obj):
            data = json.dumps(obj).encode()
            self.send_response(status)
            self.send_header("Content-Type","application/json")
            self.send_header("Content-Length",str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        def refuse(self,status,text):
            self.close_connection = True
            self.send(status,{"error":{"message":text,"type":"invalid_request_error"}})
        def allowed(self):
            # A web page can reach this address too, so it needs the key and must not be a page.
            host = (self.headers.get("Host") or "").rsplit(":",1)[0]
            if host not in ("127.0.0.1","localhost") or self.headers.get("Origin"):
                self.refuse(403,"Only apps on this Mac can use this address.")
            elif not hmac.compare_digest((self.headers.get("Authorization") or "").encode(),b"Bearer "+key.encode()):
                self.refuse(401,"The key is wrong or missing.")
            else:
                return True
        def do_GET(self):
            if self.allowed():
                if self.path.rstrip("/")=="/v1/models":
                    self.send(200,{"object":"list","data":[{"id":name,"object":"model","owned_by":"local"}]})
                else:
                    self.refuse(404,"Not found.")
        def do_POST(self):
            if not self.allowed():
                return
            if self.path.rstrip("/")!="/v1/chat/completions":
                return self.refuse(404,"Not found.")
            try:
                size = int(self.headers.get("Content-Length") or 0)
                if not 0<size<=BIGGEST:
                    return self.refuse(413,"The request is empty or too large.")
                body = json.loads(self.rfile.read(size))
                job = Job(body)
            except (ValueError,KeyError,TypeError,AttributeError) as e:
                return self.refuse(400,f"Can’t read this request. {e}"[:300])
            submit(job)
            try:
                (self.stream if body.get("stream") else self.whole)(job,body)
            except OSError:
                self.close_connection = True
            finally:
                job.gone.set()
        def left(self):
            """Whether the other end hung up while nothing was being sent."""
            ready,_,_ = select.select([self.connection],[],[],0)
            return bool(ready) and self.connection.recv(1,socket.MSG_PEEK)==b""
        def pieces(self,job):
            for piece in job.reply():
                if piece is None and self.left():
                    raise ConnectionAbortedError()
                yield piece
        def whole(self,job,body):
            message = {"role":"assistant","content":""}
            try:
                for p in self.pieces(job):
                    for k in ("content","reasoning_content"):
                        if p and k in p:
                            message[k] = message.get(k,"")+p[k]
                    if p and "tool_calls" in p:
                        message.setdefault("tool_calls",[]).extend({k:v for k,v in c.items() if k!="index"} for c in p["tool_calls"])
                    if p and "finish" in p:
                        self.send(200,{"id":"chatcmpl-"+uuid.uuid4().hex,"object":"chat.completion","created":int(time.time()),"model":name,
                                       "choices":[{"index":0,"message":message,"finish_reason":p["finish"]}],"usage":p["usage"]})
            except RuntimeError as e:
                self.refuse(400,str(e))
        def stream(self,job,body):
            self.close_connection = True
            begun = False
            top = {"id":"chatcmpl-"+uuid.uuid4().hex,"object":"chat.completion.chunk","created":int(time.time()),"model":name}
            def write(text):
                nonlocal begun
                if not begun:
                    self.send_response(200)
                    self.send_header("Content-Type","text/event-stream")
                    self.send_header("Cache-Control","no-cache")
                    self.send_header("Connection","close")
                    self.end_headers()
                    begun = True
                self.wfile.write(text.encode())
                self.wfile.flush()
            def chunk(**more):
                write("data: "+json.dumps({**top,**more},ensure_ascii=False)+"\n\n")
            def choice(delta,finish=None):
                chunk(choices=[{"index":0,"delta":delta,"finish_reason":finish}])
            try:
                for p in self.pieces(job):
                    if p is None:
                        write(": working\n\n")  # Keeps the connection open while the model reads.
                    elif "finish" in p:
                        choice({},p["finish"])
                        chunk(choices=[],usage=p["usage"])
                        write("data: [DONE]\n\n")
                    else:
                        choice(p)
            except RuntimeError as e:
                if begun:
                    write("data: "+json.dumps({"error":{"message":str(e),"type":"server_error"}})+"\n\n")
                else:
                    self.refuse(400,str(e))
    return Handler


class Service(ThreadingHTTPServer):
    daemon_threads = True
    def handle_error(self,*_):
        pass  # A client that hangs up is normal.


def key_and_config(folder,name,title,port,context,limit):
    """Pi's settings for this model, readable only by this user. The key stays the same between loads."""
    folder.mkdir(parents=True,exist_ok=True,mode=0o700)
    file = folder/"models.json"
    known = {}
    with contextlib.suppress(OSError,ValueError):
        known = json.loads(file.read_text())
    providers = known.setdefault("providers",{})
    key = (providers.get("local-models") or {}).get("apiKey") or secrets.token_urlsafe(24)
    providers["local-models"] = {
        "baseUrl":f"http://127.0.0.1:{port}/v1","api":"openai-completions","apiKey":key,
        "compat":{"supportsDeveloperRole":False,"supportsStore":False,"supportsStrictMode":False,"maxTokensField":"max_tokens"},
        "models":[{"id":name,"name":title+" (Local)","input":["text"],"reasoning":True,"thinkingLevelMap":{"off":None,"minimal":None,"xhigh":"xhigh"},
                   "contextWindow":context,"maxTokens":limit,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0}}]}
    text = json.dumps(known,indent=2)
    if not file.exists() or file.read_text()!=text:
        fresh = folder/".models.json"
        with open(os.open(fresh,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600),"w") as out:
            out.write(text)
        os.replace(fresh,file)
    choices = folder/"settings.json"
    if not choices.exists():
        choices.write_text(json.dumps({"defaultThinkingLevel":"high"},indent=2))
    return key


def serve(port,name,key,submit):
    service = Service(("127.0.0.1",port),make_handler(name,key,submit))
    threading.Thread(target=service.serve_forever,daemon=True).start()
    return service
