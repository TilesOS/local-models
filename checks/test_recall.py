"""Check that a kept conversation gives the same answers as reading it again.

With no arguments: the bookkeeping, on small made-up caches. No model is loaded.
With model names (MLX models only): the next-word odds of the real model after a few messages, a retry, a
switch of chats and a Stop, against a fresh read. Reading fresh in smaller pieces shows normal rounding.
"""
import json,subprocess,sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root))
sys.dont_write_bytecode=True
import mlx.core as mx
import recall

def small():
    from mlx_lm.models.cache import ArraysCache,KVCache,RotatingKVCache
    makes={"plain":lambda:[KVCache(),KVCache()],"window":lambda:[KVCache(),RotatingKVCache(8)],"state":lambda:[ArraysCache(1),KVCache()]}
    def feed(cache,tokens):
        """Each entry stores the tokens themselves, so its contents can be read back."""
        for size in (max(1,len(tokens)-3),1,1,1):
            part,tokens=tokens[:size],tokens[size:]
            if not part:break
            x=mx.array(part,dtype=mx.float32).reshape(1,1,-1,1)
            for c in cache:
                if hasattr(c,"cache"):c[0]=(c[0] if c[0] is not None else mx.zeros(1))*3+mx.array([sum(t*(i+1) for i,t in enumerate(part))],dtype=mx.float32)
                else:c.update_and_fetch(x,x)
            mx.eval([c.state for c in cache if not hasattr(c,"cache")],[c[0] for c in cache if hasattr(c,"cache")])
    def window(c,n):
        k=c.keys
        if type(c).__name__=="RotatingKVCache":k=c._temporal_order(k)
        else:k=k[...,:c.offset,:]
        return k.reshape(-1).tolist()[-n:]
    for name,make in makes.items():
        r=recall.Recall(make)
        base=list(range(1,21))
        cache,known=r.start(base+[90,91]);assert known==0
        feed(cache,base);r.save(base);feed(cache,[90,91,50,51,52]);r.finish(base+[90,91,50,51,52])
        saved=r.mark
        # An exact continuation uses everything.
        cache,known=r.start(base+[90,91,50,51,52,60]);assert known==25,(name,known)
        # Another reply, twice: back to the mark, or anywhere for plain caches.
        for again in range(2):
            cache,known=r.start(base+[90,92]);assert known==(21 if name=="plain" else 20),(name,known)
            for c in cache:
                if hasattr(c,"offset"):
                    assert c.offset==known and window(c,7)==[*base,90][known-7:known],(name,again,window(c,7))
            if name=="state":
                f=make();feed(f,base);assert cache[0][0].tolist()==f[0][0].tolist()
            feed(cache,[90,92,70,71]);r.finish((base+[90,92,70,71])[:known]+[90,92,70,71])
            r.tokens=(base+[90])[:known]+[90,92,70,71]
        # Another chat starts over, and so does a change of settings.
        cache,known=r.start([7,8,9]);assert known==0 and r.mark is None,(name,known)
        feed(cache,[7,8]);r.finish([7,8,9]);assert r.tokens==[7,8]
        cache,known=r.start([7,8,9],"other");assert known==0
        # A shorter question than the mark never reuses more than it has.
        cache,known=r.start(base+[1],"other");feed(cache,base);r.save(base)
        cache,known=r.start(base[:5],"other");assert known<=4,(name,known)
        print("ok  ",name)
    a=recall.shared([1,2,3],[1,2,4]),recall.shared([1,2],[1,2,3]),recall.shared([],[1]);assert a==(2,2,0),a
    print("All passed")

def real(name):
    import contextlib,one_model,worker
    worker.event=lambda *a,**k:None
    spec=dict(worker.MODELS[name]);cfg=worker.settings(spec,{"limit":64});spec["settings"]=cfg
    m=worker.MLX(spec);m.load();assert m.recall,"not in use"
    text=subprocess.run(["git","show","c3c4a16:README.md"],cwd=root,capture_output=True,text=True,check=True).stdout
    user=lambda t:{"role":"user","content":t};said=lambda t:{"role":"assistant","content":t}
    # The odds come from the real reply path, whichever engine it uses.
    name_of="vision_stream" if m.vision else "text_stream";whole=getattr(m,name_of);first=[]
    def watched(*a,**k):
        for item in whole(*a,**k):
            if not first:first.append(mx.exp(item.logprobs.reshape(-1).astype(mx.float32)));mx.eval(first)
            yield item
    setattr(m,name_of,watched)
    def odds(messages,batch=512):
        first.clear();it=m.generate(messages,dict(cfg,batch=batch));[next(it,None) for _ in range(3)];it.close()
        return first[0],m.stats["reused"],m.stats["prompt"]
    def compare(what,messages):
        kept,known,size=odds(messages)
        others=[]
        for pieces in (2048,300,256,48):m.recall.clear();others.append(odds(messages,pieces)[0])
        m.recall.clear();fresh,none,_=odds(messages);assert none==0
        gap=lambda a,b:mx.abs(a-b).sum().item()/2
        normal=max(gap(x,fresh) for x in others)
        same=mx.argmax(kept).item()==mx.argmax(fresh).item()
        ok=known>0 and same and gap(kept,fresh)<max(.03,3*normal)
        print(f"{'ok  ' if ok else 'FAIL'} {name} {what}: kept {known} of {size}, odds differ {gap(kept,fresh):.4f}, normal rounding {normal:.4f}, same top word {same}",flush=True)
        return ok
    run=lambda messages:"".join(t for k,t in m.generate(messages,cfg) if k=="delta")
    good=True
    chat=[user(text+"\n\nWhat is this app called?")]
    a=run(chat);chat+=[said(a or "Local Models."),user("Name three of its shortcuts.")]
    good&=compare("second message",chat)
    b=run(chat);run(chat);good&=compare("after a retry",chat)
    chat+=[said(b or "Unload."),user("Which one stops a reply?")]
    chat+=[said("Command-Period"),user("And which one opens settings?")]
    def replay(noisy):
        """The same messages in the same order, with whole replies and a Stop, or barely a word each time."""
        m.recall.clear()
        for n in (1,3,5):
            stream=m.generate(chat[:n],cfg)
            for _ in zip(range(5 if n==5 else 999) if noisy else range(1),stream):pass
            stream.close()
        return odds(chat)[0]
    moved=mx.abs(replay(True)-replay(False)).sum().item()/2;good&=moved<.002
    print(f"{'ok  ' if moved<.002 else 'FAIL'} {name} what was written or stopped leaves no trace: odds differ {moved:.4f}",flush=True)
    good&=compare("later in the chat",chat)
    run([user("Say hello.")])
    return good

if len(sys.argv)<2:small()
else:sys.exit(not all([real(n) for n in sys.argv[1:]]))
