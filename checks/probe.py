import sys, pathlib, time
t=time.monotonic()
root=pathlib.Path.home()/"Documents/Agents/MLX"
p = next(root.glob("*/"+sys.argv[1]+"*"))
print("Loading",p.name,flush=True)
messages=[{"role":"user","content":"What is 7 + 5? Answer with just the number."}]
if p.name.startswith('Muse'):
    from mlx_vlm import load,stream_generate
    from mlx_vlm.speculative.drafters import load_drafter,validate_drafter_compatibility
    model,processor=load(str(p))
    draft,kind=load_drafter(str(next(root.glob("meta-models/*assistant"))))
    validate_drafter_compatibility(model,draft,kind)
    print('Drafter',kind,flush=True)
    prompt=processor.apply_chat_template(messages,tokenize=False,add_generation_prompt=True,reasoning_effort='low')
    it=stream_generate(model,processor,prompt,max_tokens=128,temperature=0.,draft_model=draft,draft_kind=kind,skip_special_tokens=False)
else:
    from mlx_lm import load,stream_generate
    model,tok=load(str(p))
    prompt=tok.apply_chat_template(messages,tokenize=False,add_generation_prompt=True,enable_thinking=False)
    it=stream_generate(model,tok,prompt,max_tokens=64)
print('Loaded',round(time.monotonic()-t,1),repr(prompt[-80:]),flush=True)
for item in it:
    print(item.text,end='',flush=True)
print(' ::',item.generation_tokens,round(time.monotonic()-t,1))
