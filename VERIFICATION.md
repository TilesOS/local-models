# Local Models verification

## Migration

The move to `~/Documents/Agents/MLX` preserved all 87 files and 115,082,753,672 bytes. Compared relative paths, device IDs, file IDs, sizes and modification times before and after the same-volume rename. The index for each sharded checkpoint matched its files. This was a file identity check, not a full weight rehash.

The original Flint, Inkling and Qwen directories remain in place. Both old apps and `~/.lmstudio/extensions/backends` were moved to Trash. Existing conversations and Bionic projects remained in their original locations.

## Version 2.3, 31 December 2026

Muse in Pi 0.73.1, through its own address in the worker.

- **Project test** (`checks/test_pi.py`): fix three bugs in a small cart without touching the tests, run them, add a JSON file, then explain in a follow-up. Right in all five tries, three at Low and two at High effort, in 31 to 62 s for the fix. One small task repeated is not a measure of coding skill.
- **Chat memory**: each request read only what was new, 112 to 784 tokens, after a first 3,300.
- **Full session**: 63,246 tokens took 142 s to read once and the next message 1.9 s, both answered right, peak 22.9 GiB.
- **Memory**: the engine kept helper notes for the whole prompt, though these helpers see 2,048 tokens back. Keeping only that part cut a 13,333-token chat from 22.3 to 19.3 GiB with the same reply. A 32,899-token chat had reached 32.0 GiB. Qwen3.8 uses the same change.
- **Speed**: a file-writing request ran at 37 to 38 tok/s with the helper and 17 without, with and without randomness.
- **Address** (`checks/test_pi_server.py`, `checks/test_worker.py`): wrong key, web pages, other hosts, pictures and oversized requests are refused, hanging up stops the model, a message sent in the app meanwhile is refused, and the app’s chat works afterwards.
- Muse sometimes writes `bash.exec` for `bash`, as in its own prompt’s examples. The address now accepts that.
- The new-chat greeting changes with each new chat and stays while it is open. All eleven fit the smallest window.

Not checked: the folder picker and Terminal window from the menu for Muse (the same code opens Flint and Inkling), Pi condensing a full session, other tools on this address, and long unattended work.

## Version 2.2, 31 December 2026

Speed. Three messages about a 2,300-token document, replies without randomness, one model at a time (`checks/bench.py`).

| Model | First word, message 2 | First word, message 3 | Writing speed, tok/s | Memory, GiB |
| --- | --- | --- | --- | --- |
| Flint | 0.4 → 0.4 s | 0.2 → 0.2 s | 139–148 → 141–152 | 23.0 → 23.0 |
| Qwen4 | 0.2 → 0.2 s | 0.2 → 0.2 s | 53–56 → 69–94 | 26.0 → 27.6 |
| Muse Glimmer | 5.4 → 0.7 s | 5.6 → 0.3 s | 11–17 → 26–34 | 29.3 → 20.5 |
| Gemma 4 | 7.9 → 1.1 s | 7.3 → 0.6 s | 10–11 → 17–23 | 27.9 → 30.5 |
| Qwen3.8 6-bit | 5.5 → 0.6 s | 5.4 → 0.2 s | 13–14 → 21–28 | 23.9 → 25.3 |
| Qwen3.8 8-bit | 4.9 → 0.6 s | 5.2 → 0.3 s | 10–11 → 17–25 | 30.0 → 31.6 |
| Bonsai | 4.9 → 0.6 s | 5.0 → 0.2 s | 48–52 → 48–52 | 7.1 → 6.0 |
| Ternary Bonsai | 5.1 → 0.7 s | 5.2 → 0.2 s | 32–37 → 32–37 | 11.1 → 9.1 |

The first message takes as long as before, 1.4 to 7.3 s here, because the document still has to be read once.

- **Draft helpers** (`checks/test_helper.py`, code / maths / prose, tok/s): Gemma 10.7 / 10.7 / 10.7 → 26.4 / 26.5 / 17.7, Qwen3.8 6-bit 12.8 / 12.8 / 12.7 → 40.4 / 39.5 / 21.8, Qwen3.8 8-bit 10.0 / 9.8 / 9.8 → 38.3 / 33.2 / 17.2, Muse 17.4 / 17.3 / 17.3 → 35.9 / 33.4 / 25.7.
- **Memory over a 1,400-token reply** peaks at 31.6 GiB for Qwen3.8 8-bit, 28.5 for Gemma and 21.5 for Muse. Without releasing spare memory along the way, Qwen3.8 8-bit reached 35.8 and Muse 32.9.
- **After a long reply** the next message reads that reply once, 3.8 s for 1,388 tokens on Qwen3.8 6-bit in the app.
- **Answers with a helper**: each model read its replies back. Of 3,120 words written with a helper, 3 were not its first choice, against 9 without one, all near ties. Some replies word things differently from before for the same reason. Qwen4’s one changed word was a 53 to 46% tie.
- **Answers from a kept chat** (`checks/test_recall.py`): the same top word as a fresh read on all six MLX models, within the rounding of fresh reads. Whole replies and a Stop left no trace.
- **DFlash helpers** are compressed to 4-bit when loaded and checked several words at a time. At full size, with the engine’s word-by-word check, they made Qwen3.8 slower.
- **Qwen4**: reads 4,500 tokens at about 1,130 against 1,100 tok/s, and repeats text it has already seen at 200 against 58.
- **Reply view** (`checks/bench_stream.sh`): at 24,000 characters an update takes 0.7 instead of 12.7 ms for prose, and 20 instead of 24 ms for text full of code and tables. Pictures of the finished replies match the old ones exactly.
- The app now builds with compiler optimisation, saves a running reply in the background, and checks memory without starting `ps`.
- `checks/test_replies.py` passed on all nine: Stop, the next message, thinking on and off, memory. `CUSTOM=1 checks/test_models.py` passed on Qwen4, Muse, Gemma, Qwen3.8 6-bit and Bonsai with a compressed cache. `checks/test_stop.py`, `checks/test_worker.py`, `checks/test_core.sh` and `checks/test_downloads.sh` passed.

- In Local Models Dev: a formatted reply with code and a table at 36 tok/s with normal sampling, a follow-up, memory, Unload and the Draft helper switch.

Tried and dropped: larger read sizes on MLX (no faster, 0.4 to 1.4 GiB more), pinning weights in memory, more CPU threads for Qwen4, laying out long replies in groups.

Inkling has no before and after. It reasons unseen even with Think off, and spent the whole reply that way in 1 of 8 tries, as it did before this version. Not checked: long chats near the context limit, helpers with other runtime versions, and models added from Discover that run in MLX VLM.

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
