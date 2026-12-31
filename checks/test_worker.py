import contextlib
import http.client
import json
from pathlib import Path
import queue
import socket
import struct
import sys
import tempfile
import threading
import time
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import api
import catalog
import manage
import worker


def joined(parts):
    out = {"thought":"","delta":""}
    for kind,text in parts:
        out[kind] += text
    return out["thought"],out["delta"]


def chunks(text,n):
    return (text[i:i+n] for i in range(0,len(text),n))


class Streams(unittest.TestCase):
    def test_muse_channels(self):
        reply=" to=self<|message|>hidden<|eom|><|start|>assistant to=user<|message|>A < B<|eot|>"
        for n in range(1,len(reply)+1):
            self.assertEqual(joined(worker.muse_channels(chunks(reply,n))),("hidden","A < B"))

    def test_thinking(self):
        cases=[("plan</think>\n\nAnswer < 3",True,("plan","\n\nAnswer < 3")),
               ("<think>plan</think>Answer",False,("plan","Answer")),
               ("Use the <think> tag",False,("","Use the <think> tag")),
               ("ran out of room",True,("ran out of room","")),
               ("  <b",False,("","  <b"))]
        for text,inside,expected in cases:
            for n in range(1,len(text)+1):
                self.assertEqual(joined(worker.split_thinking(chunks(text,n),"<think>","</think>",inside)),expected,(text,n))


class Stop(unittest.TestCase):
    def test_only_the_named_request(self):
        c=worker.Control()
        c.begin(1);c.cancel(1)
        with self.assertRaises(worker.Cancelled):c.check()
        c.begin(2);c.check()
        c.cancel(1);c.check()

    def test_stop_before_start(self):
        c=worker.Control()
        c.cancel(3);c.begin(3)
        self.assertTrue(c.stopped)


class Settings(unittest.TestCase):
    def test_catalog(self):
        entries=catalog.builtin()
        self.assertEqual(len(entries),9)
        for model in entries:
            self.assertTrue((worker.ROOT/model["path"]).is_dir())
            self.assertNotIn("boop-agent",model["path"])
            self.assertIn(model["thinking"],("toggle","always","none"))
            self.assertEqual(worker.settings(model,{})["version"],"original")

    def test_settings(self):
        with self.assertRaises(ValueError):worker.settings(worker.MODELS["qwen4"],dict(context=4096,limit=4096))
        with self.assertRaises(ValueError):worker.settings(worker.MODELS["flint"],dict(profile="other"))
        self.assertEqual(worker.settings(worker.MODELS["flint"],{})["context"],262144)
        self.assertEqual(worker.settings(worker.MODELS["bonsai"],{"from_a_newer_app":1})["context"],32768)

    def test_version(self):
        with self.assertRaises(ValueError):manage.version_path("rec","../abc")
        self.assertTrue(manage.version_path("llama","b12992").is_relative_to(manage.STORE))


class Adding(unittest.TestCase):
    def setUp(self):
        self.dir=tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.path=Path(self.dir.name).resolve()

    def test_names(self):
        self.assertEqual(catalog.split_name("Qwen3.8-27B-MLX-6bit"),("Qwen3.8","27B · 6-bit"))
        self.assertEqual(catalog.split_name("gemma-4-31B-it-MLX-6bit"),("gemma 4","31B · 6-bit"))
        self.assertEqual(catalog.split_name("Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002"),("Qwen4","35B · A3B · UD-Q4_K_XL"))
        self.assertEqual(catalog.split_name("Llama-3.1-8B-Instruct.Q4_K_M"),("Llama 3.1","8B · Q4_K_M"))

    def test_refuses_custom_code(self):
        (self.path/"config.json").write_text(json.dumps({"model_type":"llama","model_file":"evil.py"}))
        with self.assertRaisesRegex(ValueError,"own Python code"):catalog.inspect(self.path)

    def test_refuses_partial_download(self):
        (self.path/"config.json").write_text(json.dumps({"model_type":"llama"}))
        with self.assertRaisesRegex(ValueError,"missing"):catalog.inspect(self.path)

    def test_gguf(self):
        def text(s):return struct.pack("<Q",len(s.encode()))+s.encode()
        rows=[("general.architecture",8,text("llama")),("llama.context_length",4,struct.pack("<I",8192)),
              ("tokenizer.ggml.tokens",9,struct.pack("<IQ",8,2)+text("a")+text("b")),
              ("tokenizer.chat_template",8,text("{% if enable_thinking %}"))]
        body=b"GGUF"+struct.pack("<IQQ",3,0,len(rows))+b"".join(text(k)+struct.pack("<I",t)+v for k,t,v in rows)
        file=self.path/"Tiny-1B-Q4_K_M.gguf"
        file.write_bytes(body)
        found=catalog.inspect(file)
        self.assertEqual((found["name"],found["contextMax"],found["thinking"],found["port"]),("Tiny",8192,"toggle",9932))
        self.assertEqual(worker.settings(found,{})["context"],8192)
        file.write_bytes(body[:60])
        with self.assertRaises(ValueError):catalog.inspect(file)


class FakeMuse:
    """Stands in for the model: yields scripted text the way Muse writes it."""
    spec = {"efforts":["low","high"]}
    cfg = {"effort":"low"}
    def __init__(self):
        self.script,self.wait,self.asked = "",None,None
    def generate(self,messages,cfg,tools=None):
        self.asked,self.stats = (messages,cfg,tools),{"prompt":9,"reused":4,"output":3,"reason":"stop"}
        def pieces():
            for c in chunks(self.script,5):
                if self.wait:
                    while True:
                        worker.CONTROL.check()
                        time.sleep(.01)
                yield c
        if self.script=="boom":
            raise ValueError("exceeds the context window")
        yield from worker.muse_channels(pieces(),bool(tools))


TOOLS = [{"type":"function","function":{"name":"write","description":"","parameters":{"type":"object","properties":{
    "path":{"type":"string"},"content":{"type":"string"},"lines":{"type":"integer"},"edits":{"type":"array"}}}}}]
CALL = (" to=self<|message|>plan<|eom|><|start|>assistant to=commentary<|message|>Writing.<|eom|><|start|>assistant to=write<|message|>"
        '<atem:function_calls>\n<atem:invoke name="write">\n<atem:parameter name="path">a.json</atem:parameter>\n'
        '<atem:parameter name="content">{"a": 1}\n</atem:parameter>\n<atem:parameter name="lines">2</atem:parameter>\n'
        '<atem:parameter name="edits">[{"x": "</b>"}]</atem:parameter>\n</atem:invoke>\n</atem:function_calls>')


class Pi(unittest.TestCase):
    def setUp(self):
        self.engine,self.inbox = FakeMuse(),queue.Queue()
        self.service = api.serve(0,"m","secret",self.inbox.put)
        self.port = self.service.server_address[1]
        def work():
            while job := self.inbox.get():
                worker.CONTROL.begin(1,job.gone)
                worker.help_pi(self.engine,job)
        self.worker = threading.Thread(target=work,daemon=True)
        self.worker.start()
    def tearDown(self):
        self.inbox.put(None);self.worker.join(5);self.service.shutdown();self.service.server_close()
        worker.CONTROL.begin(0)
    def ask(self,body,path="/v1/chat/completions",**headers):
        conn = http.client.HTTPConnection("127.0.0.1",self.port,timeout=10)
        conn.request("POST",path,json.dumps(body),{"Authorization":"Bearer secret",**headers})
        with contextlib.closing(conn),conn.getresponse() as r:
            return r.status,r.read().decode()
    def body(self,**more):
        return {"model":"m","messages":[{"role":"user","content":[{"type":"text","text":"hi"}]}],"tools":TOOLS,**more}

    def test_tool_call(self):
        """Every split of the text gives the same call, and a JSON file stays text."""
        for n in range(1,60):
            job = api.Job(self.body())
            for piece in worker.muse_channels(chunks(CALL+"<|eot|>",n),True):
                job.out.put(piece)
            job.out.put(("done",{}))
            got = list(job.reply())
            call = next(p for p in got if "tool_calls" in p)["tool_calls"][0]
            self.assertEqual(call["function"]["name"],"write")
            self.assertEqual(json.loads(call["function"]["arguments"]),{"path":"a.json","content":'{"a": 1}\n',"lines":2,"edits":[{"x":"</b>"}]})
            self.assertEqual("".join(p.get("content","") for p in got),"Writing.")
            self.assertEqual("".join(p.get("reasoning_content","") for p in got),"plan")
            self.assertEqual(got[-1]["finish"],"tool_calls")
    def test_tool_names(self):
        for written,meant in (("write.exec","write"),("functions.write","write"),("write","write"),("other.thing","other.thing")):
            text = f'<atem:invoke name="{written}">\n<atem:parameter name="path">2</atem:parameter>\n</atem:invoke>'
            self.assertEqual(api.parse_call(text,TOOLS),(meant,{"path":"2" if meant=="write" else 2}))
    def test_two_calls_and_a_cut_one(self):
        second = CALL[CALL.index("<|start|>assistant to=write"):]
        for text,count in ((CALL+"<|eom|>"+second+"<|eot|>",2),(CALL+"<|eom|>"+second[:-60],1)):
            self.engine.script = text
            reply = json.loads(self.ask(self.body())[1])["choices"][0]["message"]
            self.assertEqual(len(reply["tool_calls"]),count)
            self.assertEqual(len({c["id"] for c in reply["tool_calls"]}),count)
    def test_stream_and_what_the_model_sees(self):
        self.engine.script = CALL+"<|eot|>"
        history = [{"role":"user","content":"hi"},
                   {"role":"assistant","content":None,"reasoning_content":"r","tool_calls":[{"id":"c1","type":"function","function":{"name":"write","arguments":'{"path":"b"}'}}]},
                   {"role":"tool","tool_call_id":"c1","content":"ok"}]
        status,text = self.ask(self.body(stream=True,messages=history,reasoning_effort="high",max_tokens=999999))
        lines = [x[6:] for x in text.split("\n\n") if x.startswith("data: ")]
        self.assertEqual((status,lines[-1]),(200,"[DONE]"))
        self.assertEqual(json.loads(lines[-2])["usage"]["prompt_tokens_details"]["cached_tokens"],4)
        self.assertEqual(json.loads(lines[-3])["choices"][0]["finish_reason"],"tool_calls")
        messages,cfg,tools = self.engine.asked
        self.assertEqual(messages[1]["tool_calls"][0]["function"]["arguments"],{"path":"b"})
        self.assertEqual((messages[1]["reasoning_content"],messages[2]["tool_call_id"]),("r","c1"))
        self.assertEqual((cfg["effort"],cfg["limit"],cfg["context"]),("high",worker.PI["limit"],worker.PI["context"]))
    def test_refusals(self):
        self.engine.script = " to=user<|message|>ok<|eot|>"
        self.assertEqual(self.ask(self.body(),Authorization="Bearer nope")[0],401)
        self.assertEqual(self.ask(self.body(),Origin="https://example.com")[0],403)
        self.assertEqual(self.ask(self.body(),Host="evil.example")[0],403)
        self.assertEqual(self.ask(self.body(),"/v1/other")[0],404)
        self.assertEqual(self.ask({"messages":[]})[0],400)
        self.assertEqual(self.ask({"messages":[{"role":"user","content":[{"type":"image_url"}]}]})[0],400)
        self.assertIn("ok",self.ask(self.body())[1])
        self.engine.script = "boom"
        for stream in (True,False):
            status,text = self.ask(self.body(stream=stream))
            self.assertEqual(status,400);self.assertIn("context window",text)
    def test_hanging_up_stops_the_model(self):
        self.engine.script,self.engine.wait = " to=user<|message|>never",True
        conn = socket.create_connection(("127.0.0.1",self.port))
        data = json.dumps(self.body(stream=True)).encode()
        conn.sendall(b"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer secret\r\nContent-Length: "+str(len(data)).encode()+b"\r\n\r\n"+data)
        for _ in range(200):
            if worker.PI_BUSY.is_set():break
            time.sleep(.01)
        self.assertTrue(worker.PI_BUSY.is_set())
        conn.close();begun = time.monotonic()
        while worker.PI_BUSY.is_set() and time.monotonic()-begun<6:time.sleep(.02)
        self.assertFalse(worker.PI_BUSY.is_set())
    def test_config(self):
        with tempfile.TemporaryDirectory() as d:
            folder = Path(d)/"pi"
            key = api.key_and_config(folder,"m","M",1,65536,100)
            self.assertEqual(key,api.key_and_config(folder,"m","M",2,65536,100))
            self.assertEqual((folder/"models.json").stat().st_mode&0o777,0o600)
            self.assertIn(":2/",(folder/"models.json").read_text())
            self.assertGreater(len(key),30)


if __name__=="__main__":unittest.main()
