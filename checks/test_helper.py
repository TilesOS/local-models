"""Check that a draft helper leaves the answers alone.  python3 checks/test_helper.py gemma ...

Writes greedy replies with and without the helper, then has the model itself read each reply back in one plain
pass. Every word should be the model's own first choice there, or practically tied with it. The reply written
without a helper shows how far plain rounding moves things. Also covers speed on code, maths and prose.
"""
import sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
sys.path[:0]=[str(root),str(root/"checks")]
sys.dont_write_bytecode=True
import one_model,worker
import mlx.core as mx
worker.event=lambda *a,**k:None
tasks={"code":"Write a Python class for an LRU cache with get, put and delete, with type hints and docstrings. Only code.",
"maths":"A train leaves at 9:40 at 84 km/h. A second leaves the same station at 10:10 at 112 km/h. When does the second catch up? Show the steps.",
"prose":"Write a short story about a lighthouse keeper who finds a letter."}
bad=[]
for name in sys.argv[1:]:
    spec=dict(worker.MODELS[name]);cfg=worker.settings(spec,{"limit":260,"custom":True,"temp":0,"topP":1,"topK":1});spec["settings"]=cfg
    m=worker.MLX(spec);m.load();helper=dict(m.draft_args);assert helper,"no helper"
    lm=m.model.language_model;whole=m.vision_stream;seen=[]
    def watched(ids,*a,**k):
        seen[:]=[list(ids),[]]
        for x in whole(ids,*a,**k):
            seen[1].append(int(x.token));yield x
    m.vision_stream=watched
    for task,q in tasks.items():
        row=[]
        for use in (helper,{}):
            m.draft_args=use;m.recall.clear()
            for _ in m.generate([{"role":"user","content":q}],cfg):pass
            ids,out=seen[0],list(seen[1])
            if out and len(out)>1 and out[-1]==out[-2]:out.pop()
            for k in ("_position_ids","_rope_deltas"):
                if hasattr(lm,k):setattr(lm,k,None)
            odds=lm(mx.array([ids+out[:-1]]),cache=m.recall.make()).logits[0,len(ids)-1:].astype(mx.float32)
            p=mx.softmax(odds,axis=-1);mine=mx.take_along_axis(p,mx.array(out)[:,None],axis=-1)[:,0];gap=p.max(axis=-1)-mine
            row.append((m.stats["tps"],int((gap>0).sum().item()),len(out),gap.max().item(),mx.log(mine).mean().item()))
        (a,na,la,ga,pa),(b,nb,lb,gb,pb)=row
        ok=ga<max(.12,2*gb);bad+=[] if ok else [(name,task)]
        print(f"{'ok  ' if ok else 'FAIL'} {name} {task}: {b:.1f} -> {a:.1f} tok/s | not first choice: helper {na}/{la}, widest gap {ga:.3f}; plain {nb}/{lb}, {gb:.3f} | mean log odds {pa:.3f} vs {pb:.3f}",flush=True)
print("Failures",bad);sys.exit(bool(bad))
