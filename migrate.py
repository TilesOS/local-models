"""One-time, same-volume migration. Never merges or replaces a library."""
import json
import os
import subprocess
from pathlib import Path

home = Path.home()
agents = home / "Documents/Agents"
old = home / ".lmstudio"
library = agents / "MLX"
support = agents / "Local Models"
vendor = old / "extensions/backends/vendor/_amphibian"
runtime = support / "runtime"
layers = ["cpython3.11-mac-arm64@11", "framework-torch-mac-arm64@4", "app-omlx-mac26-arm64@36"]

def snapshot(root):
    files = {}
    for path in sorted(root.rglob("*")):
        if path.is_symlink():
            raise RuntimeError(f"Unexpected link {path}")
        if path.is_file():
            s = path.stat()
            files[str(path.relative_to(root))] = [s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns]
    return files

def main():
    source = old / "models"
    if os.path.lexists(library) or os.path.lexists(support) or source.is_symlink():
        raise SystemExit("Already installed or destination exists. Nothing changed.")
    if source.stat().st_dev != agents.stat().st_dev:
        raise SystemExit("Refusing cross-volume migration")
    files = snapshot(source)
    configs = list(source.glob("*/*/config.json"))
    if len(configs) != 7:
        raise SystemExit("Inventory changed")
    for config in configs:
        directory = config.parent
        index = directory / "model.safetensors.index.json"
        shards = set(json.loads(index.read_text())["weight_map"].values()) if index.exists() else {"model.safetensors"}
        if shards != {p.name for p in directory.glob("*.safetensors")}:
            raise SystemExit(f"Unexpected shards in {directory}")
    runtime.mkdir(parents=True, mode=0o700)
    for layer in layers:
        subprocess.run(["/bin/cp", "-cR", vendor / layer, runtime / layer], check=True)
        for f in ["pyvenv.cfg", "sitecustomize.py", "lib/python3.11/site-packages/sitecustomize.py"]:
            target = runtime / layer / f
            if target.is_file():
                target.write_text(target.read_text().replace(str(vendor), str(runtime)))
    for link in runtime.rglob("*"):
        if link.is_symlink() and not (link.exists() and link.resolve().is_relative_to(runtime)):
            raise RuntimeError(f"Check runtime link {link}")
    subprocess.run([runtime / layers[-1] / "bin/python","-I","-c",
        "import sys,mlx.core as mx,mlx_lm,mlx_vlm; print(sys.path,mx.__version__,mx.default_device(),flush=True); assert not any('.lmstudio' in p for p in sys.path)"],check=True,
        env={**os.environ, "HF_HUB_OFFLINE":"1", "HF_HUB_DISABLE_TELEMETRY":"1"})
    (support / "migration.json").write_text(json.dumps(files,indent=2))
    if subprocess.run(["pgrep","-if",r"^(/Applications/(Bionic|LM Studio)\.app/|/Users/tylermcclure/\.lmstudio/)"],stdout=subprocess.DEVNULL).returncode != 1:
        raise RuntimeError("Quit model apps first")
    if snapshot(source) != files or os.path.lexists(library):
        raise RuntimeError("Files have changed")
    source.rename(library)
    if snapshot(library) != files:
        raise RuntimeError("Review the migration manifest")
    print(f"Verified {len(files)} files ({sum(s[2] for s in files.values()):,} bytes), identical inodes after migration")
if __name__ == "__main__":
    main()
