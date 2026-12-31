import sys
from pathlib import Path
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import worker
import manage

class Tests(unittest.TestCase):
    def test_muse_channels(self):
        reply=" to=self<|message|>hidden<|eom|><|start|>assistant to=user<|message|>A < B<|eot|>"
        for n in range(1,len(reply)+1):
            self.assertEqual("".join(worker.muse_visible(reply[i:i+n] for i in range(0,len(reply),n))),"A < B")
    def test_catalog(self):
        self.assertEqual(len(worker.MODELS),9)
        for model in worker.MODELS.values():
            self.assertTrue((worker.ROOT/model['path']).is_dir())
            self.assertNotIn('boop-agent',model['path'])
            self.assertNotIn('.lmstudio',model['path'])
            self.assertEqual(worker.settings(model,{})['version'],'original')
    def test_settings(self):
        with self.assertRaises(ValueError):worker.settings(worker.MODELS['qwen4'],dict(context=4096,limit=4096))
        with self.assertRaises(ValueError):worker.settings(worker.MODELS['flint'],dict(profile='other'))
        self.assertEqual(worker.settings(worker.MODELS['flint'],{})['profile'],'prefill')
    def test_version(self):
        with self.assertRaises(ValueError):manage.version_path('rec','../abc')
        self.assertTrue(manage.version_path('llama','b12992').is_relative_to(manage.STORE))
if __name__=='__main__':unittest.main()
