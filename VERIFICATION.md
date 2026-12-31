# Local Models verification

## Migration

The move to `~/Documents/Agents/MLX` preserved all 87 files and 115,082,753,672 bytes. Compared relative paths, device IDs, file IDs, sizes and modification times before and after the same-volume rename. The index for each sharded checkpoint matched its files. This was a file identity check, not a full weight rehash.

The original Flint, Inkling and Qwen directories remain in place. Both old apps and `~/.lmstudio/extensions/backends` were moved to Trash. Existing conversations and Bionic projects remained in their original locations.

## Version 2.1, 30 December 2026

Discover and downloads, checked with the app’s own code in a separate copy with its own data.

- Live search returned in about half a second, with lmstudio-community first. Each of the three publishers’ models was grouped, rated and given a suggestion.
- SmolLM3 3B 4-bit (1.7 GB, MLX) was paused at 424 MB, resumed in a new process, matched its hashes, joined the list without leaving the open model, and answered 13 to 7 + 6.
- Bonsai 1.7B Q1_0 (GGUF) waited behind another download, went ahead when that one was paused, and answered through llama.cpp.
- Download speed was about 22 MB/s, the same as `curl` for the same file.
- `checks/test_downloads.sh`: dropped connections, pausing, a server that can’t resume, redirects, damaged files, account-only and missing models, models that run code, queueing, restarting and cancelling.
- `checks/test_core.sh`: grouping, labels, fit, suggestions, helper files, unsafe paths and links.
- Pictures drawn by the app: browse, search, versions, no results, too large, downloads, light and dark, the smallest window.

Not checked: clicking through the finished page on screen, because the Mac was locked (the page was seen on screen once before that), running out of disk space, sleep during a download, a download over 2 GB, and VoiceOver.

## Version 2.0, 30 December 2026

Checked from the source folder and in Local Models Dev, the separate test copy.

| Model | Ready | Stop | Next answer | Speed | Memory |
| --- | --- | --- | --- | --- | --- |
| Flint | 11.0 s | 0.00 s | 0.32 s | 200 tok/s | 21.7 GiB |
| Inkling 2 Mini | 3.3 s | 0.00 s | 0.99 s | 32 tok/s | 21.3 GiB |
| Qwen4 | 4.3 s | 0.00 s | 0.32 s | 52 tok/s | 24.7 GiB |
| Muse Glimmer | 5.3 s | 0.21 s | 9.20 s, always thinks first | 14 tok/s | 27.4 GiB |
| Gemma 4 | 5.1 s | 0.11 s | 0.66 s | 15 tok/s | 24.1 GiB |
| Qwen3.8 6-bit | 3.8 s | 0.09 s | 0.55 s | 19 tok/s | 21.0 GiB |
| Qwen3.8 8-bit | 5.1 s | 0.12 s | 0.64 s | 15 tok/s | 27.2 GiB |
| Bonsai | 1.9 s | 0.03 s | 0.28 s | 72 tok/s | 4.6 GiB |
| Ternary Bonsai | 2.5 s | 0.04 s | 0.32 s | 48 tok/s | 7.7 GiB |

One run each on short prompts, so read the speeds as a guide. Inkling took 6.66 s for its next answer in the first run and 0.99 s in a repeat, the same as without a stop before it.

- `checks/test_replies.py`: every model stopped mid-reply, stayed loaded, remembered the stopped exchange, and returned thinking, speed and memory.
- `checks/test_models.py`: every model answered 12, then 13. Pi’s help ran for Flint and Inkling. Flint, Qwen4, Muse and Bonsai also passed with `CUSTOM=1`.
- `checks/test_stop.py`: an outside listener on port 9931 was left alone, and closing the app mid-reply freed the port in 0.24 s.
- `checks/test_worker.py` and `checks/test_core.sh` passed. They cover settings and chats from version 1.0, context after Stop, Markdown and model names.
- In the app: formatted replies, following and scrolling during a reply, Stop then a follow-up, reading another chat during a reply, swapping models, rename, Trash, a GGUF added to the list and then removed, light and dark, the smallest window, a hidden sidebar, a refused load and quitting mid-reply.

Not checked: choosing a model through the file panel (the inspector behind it and the saved entry were checked directly), a Pi session beyond its help, installing a runtime from the new window, VoiceOver, and replies near the context limit.

## Version 1.0

The notes below describe the first version and its migration.

### Local inference

After removal, the installed worker produced 12 for 7 + 5, then 13 for a request to add one to its previous answer, for each entry below. The worker stopped after each pair. The test used the original runtime settings. The final packaging change disabled Python bytecode writes. A follow-up Bonsai test with those writes disabled also returned 12 and 13, and Flint reached Ready in the signed app and unloaded.

| Model | Default test | Additional settings tested separately |
| --- | --- | --- |
| Flint | Passed | Decode profile, 8,192 context |
| Inkling 2 Mini | Passed | 8,192 context, native Ollama sampling |
| Qwen4 | Passed | 8,192 context, flash attention on, Q8 cache |
| Muse Glimmer | Passed with DFlash | Assistant disabled |
| Gemma 4 | Passed | 8-bit KV cache, prefill batch 512 |
| Qwen3.8 6-bit | Passed | 8-bit KV cache, prefill batch 512 |
| Qwen3.8 8-bit | Passed | Default only |
| Bonsai | Passed | 8-bit KV cache, prefill batch 512 |
| Ternary Bonsai | Passed | Default only |

- `INSTALLED=1 python3 checks/test_models.py` runs two-turn probes on the installed resources. Inspect answers in its output. The script fails on startup errors, an empty reply, a failed Pi help command or a port left open.
- `CUSTOM=1 python3 checks/test_models.py flint inkling qwen4 muse gemma qwen6 bonsai` repeats the alternate setup. The custom calls also requested a seed of 22, 512 output tokens, temperature 0.1, top K 20 and top P 0.9. A valid response does not establish that every engine honors every parameter.
- `python3 checks/test_stop.py` verified an outside listener was left intact and an interrupted Qwen4 response released port 9931.
- `python3 checks/test_worker.py` passed the four local checks of that version covering model inventory, settings, version paths and Muse streaming delimiters.

### App and runtime management

- Native chat returned 27 for 15 + 12. After restart the saved thread produced 30 for a request to add three. Switching models unloaded Bonsai. The test conversation was moved to Trash.
- Confirmed both Pi clients launched their help using their offline configurations. Verified the Flint project picker in the app. No coding session or project edits were requested from Pi.
- The app displayed the original llama.cpp version and a numbered publisher build. Temporary installer checks covered rec, Ollama, llama.cpp and the MLX Python environment. The installers checked binaries or imports only. Inference tests used the existing engines, not the candidate releases.
- After closing the last model the signed app verified with `codesign --verify --strict`, the worker lock was free and no servers were listening on ports 11500, 11501 or 9931.
