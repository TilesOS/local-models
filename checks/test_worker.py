import json
from pathlib import Path
import struct
import sys
import tempfile
import threading
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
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


if __name__=="__main__":unittest.main()
