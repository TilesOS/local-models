"""Runtime store. Install alongside the original versions. Never update a model in place."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import sys
import tarfile
import tempfile


ROOT = Path.home() / "Documents/Agents"
STORE = ROOT / "Local Models/versions"
REPOS = {"rec":"recursive-oss/rec","llama":"ggml-org/llama.cpp","ollama":"ollama/ollama"}
PACKAGES = ("mlx","mlx-lm","mlx-vlm")
BASE = {"rec":"0.1.1","llama":"b12992","ollama":"0.40.17-rc4","mlx":"0.33.0 / 0.32.3.dev9 / 0.8.1"}


def fetch(url,out=None):
    args=["/usr/bin/curl","--disable","-fsSL","--proto","=https","--proto-redir","=https",
          "--connect-timeout","12","--max-time","900" if out else "35","--retry","1",
          "-A","LocalModelsMac/1.0"]
    if out:
        args+=["-o",str(out)]
    return sp.check_output(args+[url],stderr=sp.PIPE)


def release(family):
    if family=="mlx":
        versions=[json.loads(fetch(f"https://pypi.org/pypi/{name}/json"))["info"]["version"] for name in PACKAGES]
        if not all(re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,3}",v) for v in versions):
            raise ValueError("No stable MLX combination found.")
        return {"version":"_".join(versions),"packages":versions}
    repo=REPOS[family]
    suffix="?per_page=5" if family=="llama" else "/latest"
    info=json.loads(fetch(f"https://api.github.com/repos/{repo}/releases{suffix}"))
    for item in info if isinstance(info,list) else [info]:
        tag=item["tag_name"]
        if (item.get("prerelease") and family!="llama") or item.get("draft") or not re.fullmatch(r"b\d+|v?\d+\.\d+\.\d+",tag):
            continue
        name={"rec":"rec-darwin-arm64","ollama":"ollama-darwin.tgz",
              "llama":f"llama-{tag}-bin-macos-arm64.tar.gz"}[family]
        for asset in item["assets"]:
            if asset["name"]!=name:
                continue
            digest=asset.get("digest") or ""
            url=f"https://github.com/{repo}/releases/download/{tag}/{name}"
            if asset["browser_download_url"]!=url or not re.fullmatch("sha256:[0-9a-f]{64}",digest):
                raise ValueError("The publisher has no matching SHA-256 digest for this release.")
            return {"version":tag.removeprefix("v"),"url":url,"digest":digest[7:],"size":asset["size"]}
    raise ValueError("No supported Apple Silicon release found.")


def version_path(family,version):
    if family not in BASE or not re.fullmatch(r"[0-9a-z][0-9a-z._-]{0,80}",version) or ".." in version:
        raise ValueError("Invalid runtime selection.")
    return STORE/family/version


def installed(family,version):
    dest=version_path(family,version)
    meta=json.loads((dest/"installed.json").read_text())
    path=dest/meta["exe"]
    if not path.is_relative_to(dest) or ".." in path.parts or not os.access(path,os.X_OK):
        raise ValueError("Runtime not available. Choose Original in Model settings.")
    return path


def install(family,expected):
    info=release(family)
    version=info["version"]
    if version!=expected:
        raise ValueError("A different release is available. Check again before installing.")
    dest=version_path(family,version)
    if dest.exists():
        installed(family,version)
        return
    dest.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as d:
        tmp=Path(d)
        stage=tmp/"contents"
        stage.mkdir()
        if family=="mlx":
            uv="/opt/homebrew/bin/uv"
            sp.run([uv,"venv","--python","/opt/homebrew/bin/python3.12","--relocatable",stage/"env"],check=True,stderr=sp.PIPE)
            exe=stage/"env/bin/python"
            sp.run([uv,"pip","install","--python",exe,"--only-binary",":all:","--default-index","https://pypi.org/simple"]+
                   [f"{k}=={v}" for k,v in zip(PACKAGES,info["packages"])],check=True,stderr=sp.PIPE,timeout=1200)
            check=[exe,"-I","-c","import mlx.core,mlx_lm,mlx_vlm; from mlx_vlm.speculative.drafters import load_drafter"]
        else:
            archive=tmp/"download"
            fetch(info["url"],archive)
            with archive.open("rb") as f:
                if archive.stat().st_size!=info["size"] or hashlib.file_digest(f,"sha256").hexdigest()!=info["digest"]:
                    raise ValueError("Download did not match the publisher digest.")
            if family=="rec":
                exe=stage/"rec"
                archive.rename(exe)
                exe.chmod(0o755)
            else:
                with tarfile.open(archive,"r:gz") as tar:
                    tar.extractall(stage,filter="data")
                binary="llama-server" if family=="llama" else "ollama"
                choices=[p for p in stage.rglob(binary) if p.is_file() and os.access(p,os.X_OK)]
                if len(choices)!=1:
                    raise ValueError("Unexpected runtime archive layout.")
                exe=choices[0]
            check=[exe,"--version"]
            if family=="llama":
                opts=sp.check_output([exe,"--help"],stderr=sp.STDOUT,timeout=25,text=True)
                if not all(x in opts for x in ("--lazy-mode","--load-mode","--mmproj","--cors-origins")):
                    raise ValueError("This build lacks settings used by the Qwen4 launcher.")
                launcher=(ROOT/"Qwen/qwen4").read_text()
                original='llama_dir="$qwen_dir/runtime/llama-b12992"'
                if original not in launcher:
                    raise ValueError("Review the customized Qwen4 launcher before updating.")
                # Keep model paths based at Agents/Qwen, selecting only the new binary directory.
                launcher=launcher.replace(original,'qwen_dir="$HOME/Documents/Agents/Qwen"\nllama_dir="$LOCAL_LLAMA_BIN"')
                (stage/"qwen4").write_text(launcher)
                (stage/"qwen4").chmod(0o755)
        sp.run(check,timeout=90,stdout=sp.PIPE,stderr=sp.PIPE,check=True)
        info["exe"]=str(exe.relative_to(stage))
        (stage/"installed.json").write_text(json.dumps(info,indent=2))
        stage.rename(dest)


def main():
    os.environ.pop("DYLD_LIBRARY_PATH",None)
    action,family,*args=sys.argv[1:]
    if family not in BASE:
        raise ValueError("Unknown family")
    if action=="check":
        info=release(family)
        print(json.dumps(info))
    elif action=="install":
        install(family,args[0])
        print(json.dumps({"version":args[0]}))
    else:
        raise ValueError("Unknown operation")


if __name__=="__main__":
    try:
        main()
    except Exception as error:
        detail=getattr(error,"stderr",None)
        print(json.dumps({"error":(detail.decode(errors="replace")[-400:] if detail else str(error))}))
        sys.exit(1)
