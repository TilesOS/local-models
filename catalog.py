"""The model list. Built-in entries ship with the app. Added ones live in a JSON file the user owns."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import pkgutil
import re
import struct
import sys

ROOT = Path.home() / "Documents/Agents"
SUPPORT = Path(os.environ.get("LOCAL_MODELS_SUPPORT") or Path.home() / "Library/Application Support/Local Models")
GGUF_PORT = 9932


def builtin():
    return json.loads(Path(__file__).with_name("models.json").read_text())


def added():
    try:
        entries = json.loads((SUPPORT / "models.json").read_text())
    except (OSError, ValueError):
        return []
    return [e for e in entries if isinstance(e, dict) and {"id", "name", "family", "path"} <= set(e)]


def models():
    result = {m["id"]: m for m in builtin()}
    for entry in added():
        result.setdefault(entry["id"], entry)
    return result


def human(size):
    gib = size / 2**30
    return f"{gib:.1f} GiB" if gib < 10 else f"{gib:.0f} GiB"


def entry(path, name, variant, **extra):
    slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:40]
    digest = hashlib.sha256(str(path).encode()).hexdigest()[:8]
    return dict(id=f"added-{slug}-{digest}", name=name, variant=variant, path=str(path), added=True, **extra)


def split_name(raw):
    """Qwen3.8-27B-MLX-6bit -> name Qwen3.8, variant 27B · 6-bit"""
    raw = re.sub(r"-\d{5}-of-\d{5}$", "", raw)
    # Keep names such as UD-Q4_K_XL in one piece.
    raw = re.sub(r"(?i)[-_.]((?:ud-)?i?q\d(?:_[a-z0-9]+)*)(?=$|[-.])", lambda m: "-" + m[1].replace("-", "\0").replace("_", "\1"), raw)
    parts = [p for p in re.split(r"[-_](?=[A-Za-z0-9])", raw) if p.lower() not in ("mlx", "gguf", "instruct", "it")]
    head, tail = [], []
    for part in parts:
        special = re.fullmatch(r"(?i)\d+(\.\d+)?b|a\d+b|\d+bit|i?q\d.*|bf16|f16|fp16|ud.*|nvfp4", part)
        (tail if special or tail else head).append(re.sub(r"(?i)^(\d+)bit$", r"\1-bit", part))
    return " ".join(head) or raw, " · ".join(tail[:4]).replace("\0", "-").replace("\1", "_")


def inspect_mlx(path):
    config = json.loads((path / "config.json").read_text())
    if config.get("model_file") or config.get("auto_map"):
        raise ValueError("This model needs to run its own Python code, so it can’t be added here.")
    kind = config.get("model_type", "")
    index = path / "model.safetensors.index.json"
    shards = set(json.loads(index.read_text())["weight_map"].values()) if index.exists() else {p.name for p in path.glob("*.safetensors")}
    if not shards or any(not (path / s).is_file() for s in shards):
        raise ValueError("Some weight files are missing. Finish the download, then try again.")
    if any("draft" in a.lower() for a in config.get("architectures") or []):
        raise ValueError("This is a draft helper for another model, not a chat model.")
    template = ""
    for name in ("chat_template.jinja", "tokenizer_config.json", "chat_template.json"):
        if (path / name).is_file():
            template += (path / name).read_text(errors="replace")
    if "chat_template" not in template and not (path / "chat_template.jinja").is_file():
        raise ValueError("This model has no chat template, so it can’t hold a conversation.")
    runner = None
    for package in ("mlx_lm", "mlx_vlm"):
        remap = {}
        try:
            remap = getattr(importlib.import_module(package + ".utils"), "MODEL_REMAPPING", {})
        except ImportError:
            continue
        if re.fullmatch(r"\w+", kind) and importlib.util.find_spec(f"{package}.models.{remap.get(kind, kind)}"):
            runner = package
            break
    if not runner:
        raise ValueError(f"The installed MLX runtime doesn’t support “{kind or 'unknown'}” models yet.")
    text = config.get("text_config") or config
    limit = int(text.get("max_position_embeddings") or 32768)
    name, variant = split_name(path.name)
    bits = (config.get("quantization") or {}).get("bits")
    result = entry(path, name, variant or (f"{bits}-bit" if bits else kind), engine="MLX LM" if runner == "mlx_lm" else "MLX VLM",
                   family="mlx", runner=runner, size=human(sum((path / s).stat().st_size for s in shards)), detail=path.parent.name,
                   contextMax=max(4096, min(limit, 131072)), thinking="toggle" if "enable_thinking" in template else "none")
    try:
        saved = json.loads((path / "generation_config.json").read_text())
        sampling = {ours: saved[theirs] for ours, theirs in (("temp", "temperature"), ("topP", "top_p"), ("topK", "top_k"))
                    if isinstance(saved.get(theirs), (int, float))}
        if sampling and saved.get("do_sample", True):
            result["sampling"] = sampling
            result["defaults"] = dict(sampling)
    except (OSError, ValueError):
        pass
    return result


def gguf_metadata(path):
    """Read only the key/value header. Arrays are skipped."""
    plain = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}
    with path.open("rb") as f:
        def number(code):
            size = struct.calcsize("<" + code)
            data = f.read(size)
            if len(data) != size:
                raise ValueError("The GGUF file is incomplete.")
            return struct.unpack("<" + code, data)[0]

        def text():
            size = number("Q")
            if size > 16_000_000:
                raise ValueError("The GGUF header is damaged.")
            return f.read(size).decode(errors="replace")

        def value(kind):
            if kind in plain:
                return number(plain[kind])
            if kind == 8:
                return text()
            if kind == 9:
                inner, count = number("I"), number("Q")
                if inner in plain:
                    f.seek(count * struct.calcsize("<" + plain[inner]), 1)
                elif inner == 8:
                    for _ in range(count):
                        f.seek(number("Q"), 1)
                else:
                    raise ValueError("Unsupported GGUF header.")
                return None
            raise ValueError("Unsupported GGUF header.")

        if f.read(4) != b"GGUF":
            raise ValueError("This isn’t a GGUF model file.")
        if number("I") not in (2, 3):
            raise ValueError("This GGUF version isn’t supported.")
        number("Q")
        found = {}
        for _ in range(min(number("Q"), 4096)):
            key = text()
            item = value(number("I"))
            if item is not None:
                found[key] = item
        return found


def inspect_gguf(path):
    if path.name.lower().startswith("mmproj"):
        raise ValueError("This is an image projector. Choose the main model file instead.")
    parts = re.search(r"-(\d{5})-of-(\d{5})\.gguf$", path.name)
    files = [path]
    if parts:
        files = [path.with_name(path.name.replace(parts[0], f"-{n:05d}-of-{parts[2]}.gguf")) for n in range(1, int(parts[2]) + 1)]
        if any(not p.is_file() for p in files):
            raise ValueError("Some parts of this model are missing. Finish the download, then try again.")
    meta = gguf_metadata(files[0])
    arch = meta.get("general.architecture", "")
    template = meta.get("tokenizer.chat_template", "")
    if not template:
        raise ValueError("This model has no chat template, so it can’t hold a conversation.")
    limit = int(meta.get(f"{arch}.context_length") or 32768)
    name, variant = split_name(files[0].stem)
    result = entry(files[0], name, variant or arch, engine="llama.cpp", family="llama", port=GGUF_PORT, web=True,
                   size=human(sum(p.stat().st_size for p in files)), detail=files[0].parent.name,
                   contextMax=max(4096, min(limit, 131072)), thinking="toggle" if "enable_thinking" in template else "none")
    result["api"] = result["id"]
    return result


def inspect(path):
    path = Path(path).expanduser().resolve()
    if path.is_file() and path.suffix.lower() == ".gguf":
        return inspect_gguf(path)
    if path.is_dir():
        if (path / "config.json").is_file():
            return inspect_mlx(path)
        ggufs = sorted(p for p in path.glob("*.gguf") if not p.name.lower().startswith("mmproj"))
        if ggufs:
            return inspect_gguf(ggufs[0])
    raise ValueError("Choose an MLX model folder or a .gguf file.")


def scan():
    """Models in the shared library that aren't on the list yet."""
    known = set()
    for m in models().values():
        known.update(str((ROOT / m[key]).resolve()) for key in ("path", "helper") if key in m)
    found = []
    for config in sorted((ROOT / "MLX").glob("*/*/config.json")):
        if str(config.parent.resolve()) in known:
            continue
        try:
            found.append(inspect_mlx(config.parent))
        except (OSError, ValueError, KeyError, TypeError):
            continue
    return found


def support():
    """Model types the original runtimes can open. An empty list means it couldn't tell."""
    mlx = set()
    for package in ("mlx_lm", "mlx_vlm"):
        try:
            found = importlib.util.find_spec(package + ".models")
            names = {m.name for m in pkgutil.iter_modules(found.submodule_search_locations)}
            remap = getattr(importlib.import_module(package + ".utils"), "MODEL_REMAPPING", {})
        except (ImportError, AttributeError):
            continue
        mlx |= names | {ours for ours, theirs in remap.items() if theirs in names}
    llama, formats = set(), set()
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import manage
    try:
        # llama.cpp keeps its architecture names together, between these two.
        folder = ROOT / "Qwen/runtime" / ("llama-" + manage.BASE["llama"])
        data = (folder / "libllama.dylib").read_bytes()
        block = re.search(rb"\0clip\0(.{100,20000}?)\0\(unknown\)\0", data, re.S)
        if block:
            llama = {n.decode() for n in block[1].split(b"\0") if re.fullmatch(rb"[a-z0-9][a-z0-9_.-]{1,40}", n)}
        names = re.findall(rb"\0(p?[it]?q\d)_[0-9A-Za-z_]+(?=\0)", (folder / "libggml-base.dylib").read_bytes())
        formats = {n.decode().lower() for n in names}
    except OSError:
        pass
    return {"mlx": sorted(mlx), "llama": sorted(llama), "formats": sorted(formats)}


if __name__ == "__main__":
    try:
        if sys.argv[1] == "scan":
            print(json.dumps({"models": scan()}))
        elif sys.argv[1] == "support":
            print(json.dumps(support()))
        else:
            print(json.dumps({"models": [inspect(sys.argv[2])]}))
    except Exception as error:
        print(json.dumps({"error": str(error)[:300]}))
        sys.exit(1)
