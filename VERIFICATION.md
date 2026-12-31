# Local Models verification

## Migration

The move to `~/Documents/Agents/MLX` preserved all 87 files and 115,082,753,672 bytes. Compared relative paths, device IDs, file IDs, sizes and modification times before and after the same-volume rename. The index for each sharded checkpoint matched its files. This was a file identity check, not a full weight rehash.

The original Flint, Inkling and Qwen directories remain in place. Both old apps and `~/.lmstudio/extensions/backends` were moved to Trash. Existing conversations and Bionic projects remained in their original locations.

## Local inference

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
- `python3 checks/test_worker.py` passed the four local checks covering model inventory, settings, version paths and Muse streaming delimiters.

## App and runtime management

- Native chat returned 27 for 15 + 12. After restart the saved thread produced 30 for a request to add three. Switching models unloaded Bonsai. The test conversation was moved to Trash.
- Confirmed both Pi clients launched their help using their offline configurations. Verified the Flint project picker in the app. No coding session or project edits were requested from Pi.
- The app displayed the original llama.cpp version and a numbered publisher build. Temporary installer checks covered rec, Ollama, llama.cpp and the MLX Python environment. The installers checked binaries or imports only. Inference tests used the existing engines, not the candidate releases.
- After closing the last model the signed app verified with `codesign --verify --strict`, the worker lock was free and no servers were listening on ports 11500, 11501 or 9931.
