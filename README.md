# Local Models

Open **Local Models** from Spotlight, your Applications folder, or the shortcut in `~/Documents/Agents/Local Models`. If macOS prompts for Documents access, choose Allow so the app can read the models.

## Everyday use

1. Pick a model on the left. Qwen3.8 has separate 6-bit and 8-bit entries.
2. Use the sliders button beside **Load** to review settings. Saving changes while a model is loaded unloads it first.
3. Type a message and press Return. The first message loads the model automatically. **Load** also lets you start it before writing. Shift–Return inserts a line break.
4. **Chats** shows saved conversations. Search matches questions and answers. Reopening a chat selects its original model and uses that model’s current settings. **New Chat** starts fresh.
5. **Unload** frees the model’s memory. During a reply, Stop ends the reply and unloads the model. Incomplete replies are marked, saved and skipped on the next request. You can retry the last interrupted prompt.
6. Switching models unloads the previous one. Quitting or closing the window also ends the worker. This app runs one model at a time. It will leave a server started in another terminal alone and tell you if one of the known ports is occupied.

| Shortcut | Action |
| --- | --- |
| ⌘N | New chat |
| ⌘1 / ⌘2 | Models / Chats |
| ⇧⌘U | Unload |
| ⌘Q | Quit |

## Pi and other clients

With **Flint** or **Inkling 2 Mini** selected, choose **Open Pi…** and select a project you trust. Terminal opens in that folder. Pi can read, edit and run commands there. It uses its own instructions, sampling and history. Finish the Pi session with `/quit` or Ctrl+D at an empty prompt before switching models, unloading or quitting Local Models. Closing Terminal alone leaves the app’s model loaded.

The built-in conversation view accepts text. When Qwen4 is ready, the ••• menu opens its llama.cpp browser interface for features like image input. The same menu can copy the local API address for server-backed models. The MLX entries run directly in the worker.

| Selection | Runtime and local files | Address while loaded |
| --- | --- | --- |
| Flint INT4 | `Flint/rec`, original selective prefill profile | `127.0.0.1:11500/v1` with rec authentication |
| Inkling 2 Mini 26B A5B NVFP4 | Bundled Ollama in `Inkling/runtime`, same model store and Pi provider | `127.0.0.1:11501/v1` |
| Qwen4 35B A3B UD-Q4_K_XL | `Qwen/qwen4`, Metal, lazy embedding reads and BF16 projector | `127.0.0.1:9931/v1` |
| Muse Glimmer 1.5 30B 4-bit | MLX VLM with the paired DFlash assistant, optional in settings | In process |
| Gemma 4 31B IT 6-bit, Qwen3.8 27B 6-bit and 8-bit, Bonsai 27B 1-bit and Ternary Bonsai 27B 2-bit | MLX LM | In process |

## Settings and updates

The settings button saves choices separately for each model. More context allows longer conversations and can use more memory. Maximum reply length reserves part of that context. For MLX chat the context setting caps the prompt plus reply. On a server it configures the engine at launch. Use **Reset Defaults** and **Save Settings** to return to the original runtime and generation options.

**Runtimes** → choose a family → **Check for Updates** queries GitHub or PyPI. **Install Alongside** stages an additional release. The app checks the GitHub asset digest or resolves Python wheels in an isolated environment. It runs a binary or import check before listing the version. These checks cannot establish that every future build will support every model. Select the new version in the model’s settings, load it and try a prompt. Switch back to **Original** there at any time. An unused additional version can be moved to Trash in Runtimes.

- Flint’s prefill and decode profiles belong to the original rec release. Additional releases use stock rec and may fetch their own dependencies.
- llama.cpp uses numbered macOS ARM64 builds that may be labeled prereleases.
- MLX lists the core, LM and VLM versions in order. The original has a development build. Public releases can change compatibility, especially for low-bit weights and DFlash. Additional MLX installs use Homebrew uv and Python 3.12.
- The runtime manager updates engines. It leaves the downloaded weights in place. Your original command-line launchers remain available.

## Storage

- Models and launchers live in `~/Documents/Agents`. The shared MLX library is in `MLX`. The original provider subfolders stay intact.
- `Local Models/runtime` contains standalone copies of Python and the MLX libraries. `Local Models/versions` holds optional installs. Keep the original runtime installed. `migration.json` records the original paths, device and file identifiers, sizes and modification times.
- Conversations are ordinary local JSON files in `~/Library/Application Support/Local Models/Chats`, restricted to your user account. This is not an encrypted vault. Deleting a chat moves its file to Trash. The app stores model settings, including system instructions, in macOS preferences. The new library does not import old app conversations.
- The source is in `~/Documents/Idea`. Run `./build.sh` in that folder to create a signed local build under `build`. It does not install the build. macOS may ask for Documents access again after rebuilding. The one-time migration has already run.
- Run `python3 checks/test_worker.py` for local checks. With the app unloaded, `python3 checks/test_models.py` exercises every original model, Pi help where configured, two prompts and shutdown. `CUSTOM=1 python3 checks/test_models.py flint qwen4` exercises selected alternate settings.
