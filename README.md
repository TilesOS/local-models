# Local Models

Open **Local Models** from Spotlight, your Applications folder, or the shortcut in `~/Documents/Agents/Local Models`. If macOS prompts for Documents access, choose Allow so the app can read the models.

## Everyday use

1. Pick a model from its name at the top of the window. Choosing another model starts a new chat, and an existing chat keeps the model it began with.
2. Type a message and press Return. The first message loads the model. Shift–Return inserts a line break.
3. **Think** turns the model’s reasoning on or off. Flint and Muse always think, so they have no switch. Click **Thinking…** or **Thought for 12 s** in a reply to read the reasoning.
4. **Stop** ends the reply and keeps the model loaded. What it wrote stays in the conversation, so you can refer to it in the next message. The arrow under the last reply answers again.
5. You can read other chats or write a draft while a reply is running. One reply runs at a time.
6. The status at the top right shows the memory in use. **Unload** frees it. Sending a message in a chat that uses another model swaps them. Quitting or closing the window also ends the model.
7. Each reply shows its speed, length and time. The message box shows how much of the context the conversation fills.

This app runs one model at a time. It leaves a server you started elsewhere alone, and tells you if one of its ports is taken.

| Shortcut | Action |
| --- | --- |
| ⌘N | New chat |
| ⇧⌘M | Choose a model |
| ⇧⌘D | Discover models |
| ⌘1 to ⌘9 | Pick one of the first nine models |
| ⌘. or Esc | Stop the reply |
| ⌘, | Model settings |
| ⇧⌘U | Unload |

Rename a chat or move it to Trash from the File menu, the ••• menu or by right-clicking it.

## Adding models

**Discover models** in the sidebar searches Hugging Face. It opens on lmstudio-community, then prism-ml and unsloth. Anyone else appears only when you search, after those three. You can also paste a model’s Hugging Face link.

- **Fit** compares a version’s size, plus about 2 GB for the conversation, with this Mac’s memory. **Runs well** leaves room for other apps, **Tight** should load with other large apps closed, and **Too large** needs more than macOS lets a model use. It is an estimate, and models that read their weights lazily can use less.
- **Suggested** is the best quality that leaves the Mac comfortable, with MLX first when two are equal. The arrow beside a model shows every version.
- **Not supported yet** means the original runtimes on this Mac can’t open that kind of model.
- **Downloads** show in the sidebar and run one at a time while you chat. Pause and resume at any point, also after quitting, when they come back paused. Every file is checked against Hugging Face’s hash before the model joins your list.
- Models that ask you to accept terms open in your browser. The app does not sign in to Hugging Face.

The app contacts Hugging Face only while you use Discover or have a download running. It sends your search words and the models you pick, never your chats. MLX models go in `~/Documents/Agents/MLX` and GGUF files in `~/Documents/Agents/GGUF`, in a folder for each publisher. Unfinished downloads wait in `~/Library/Application Support/Local Models/Downloads`.

**Add from This Mac…** on the same page lists anything new in `~/Documents/Agents/MLX`, or lets you choose an MLX folder or a `.gguf` file anywhere. Those files stay where they are. MLX folders run in MLX LM or MLX VLM, GGUF files in the installed llama.cpp. The app refuses incomplete models, models that need to run their own code, draft helpers and models without a chat template.

Added models are saved in `~/Library/Application Support/Local Models/models.json`. **Remove** takes one off the list and leaves its files and chats alone. The built-in entries are in `models.json` in the source folder.

## Pi and other clients

With **Flint**, **Inkling 2 Mini** or **Muse Glimmer** selected, choose **Open Pi in a Project…** from the ••• menu and select a project you trust. Terminal opens in that folder. Pi can read, edit and run commands there. It uses its own instructions, sampling and history. Finish the Pi session with `/quit` or Ctrl+D at an empty prompt before switching models, unloading or quitting Local Models. Closing Terminal alone leaves the app’s model loaded.

**Muse in Pi** works at High effort, which Meta recommends for coding. Press Shift–Tab in Pi to change it. The app’s own effort and sampling settings don’t apply there. A Pi session holds 65,536 tokens, and Pi condenses it when it fills. While Muse works for Pi, a message sent in the app is refused until it finishes. Using Muse in both at once makes each re-read its conversation when you switch.

Pi runs commands and edits files without asking first. Work in a Git project so you can undo what it does.

Other tools that speak the OpenAI chat format can use Muse at `http://127.0.0.1:11502/v1` with the model name `muse-glimmer-1.5`, text only. The address needs the key in `~/Documents/Agents/Local Models/pi/muse/models.json`, which stays the same between loads. Only apps on this Mac can reach it.

The built-in conversation view accepts text. When Qwen4 is ready, the ••• menu opens its llama.cpp browser interface for features like image input. The same menu can copy the local API address for server-backed models. The MLX entries run directly in the worker, which also serves Muse’s address.

| Selection | Runtime and local files | Address while loaded |
| --- | --- | --- |
| Flint INT4 | `Flint/rec`, original selective prefill profile | `127.0.0.1:11500/v1` with rec authentication |
| Inkling 2 Mini 26B A5B NVFP4 | Bundled Ollama in `Inkling/runtime`, same model store and Pi provider | `127.0.0.1:11501/v1` |
| Qwen4 35B A3B UD-Q4_K_XL | `Qwen/qwen4`, Metal, lazy embedding reads, BF16 projector and its MTP draft helper | `127.0.0.1:9931/v1` |
| Muse Glimmer 1.5 30B 4-bit | MLX VLM with its draft helper | `127.0.0.1:11502/v1` with a key |
| Gemma 4 31B IT 6-bit, Qwen3.8 27B 6-bit and 8-bit | MLX VLM, each with its own draft helper | In process |
| Bonsai 27B 1-bit and Ternary Bonsai 27B 2-bit | MLX LM | In process |

## Speed

- **Follow-ups start quickly.** The model keeps what it has read of the open chat, so a new message only has to read its own last reply and what you wrote. After a very long reply that still takes a few seconds. Switching chats, or loading a model again, reads the conversation from the start once.
- **Draft helpers** are small models that guess a few words ahead. The main model checks each guess, so the answers stay its own. Muse, Gemma, Qwen3.8 and Qwen4 have one. Turn it off with **Draft helper** in the model’s settings. If a helper’s files are missing, the model runs without it. Compressing the conversation cache also switches it off on MLX models.
- The helpers are `gemma-4-31B-it-assistant` in `MLX/google`, `Qwen3.8-27B-DFlash2` in `MLX/incoai`, `Muse-Glimmer-1.5-30B-assistant` in `MLX/meta-models` and `mtp-Qwen4-35B-A3B-Q4_K.gguf` in `Qwen/models/MTP`.
- Inkling reasons a little even with Think off, where you can’t see it, and now and then spends the whole reply that way. Turn Think on to follow it.

`VERIFICATION.md` has the measurements.

## Settings and updates

The sliders button in the message box saves choices separately for each model. Most changes apply to your next message. Changes to the context on a server model, the runtime or the engine options need a reload, and the button then reads **Save and Unload**. More context allows longer conversations and can use more memory. Maximum reply length reserves part of that context. For MLX chat the context setting caps the prompt plus reply. On a server it configures the engine at launch. Use **Reset Defaults** and **Save** to return to the original runtime and generation options.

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
- `./checks/dev.sh` builds and starts **Local Models Dev**, a separate copy with its own settings and chats, for trying changes safely.
- `python3 checks/bench.py results.jsonl` times a three-message chat on every model, and `./checks/bench_stream.sh` times the reply view. `checks/test_recall.py` and `checks/test_helper.py` check that the speed-ups leave the answers alone. Run those two with the runtime’s Python. Tests that load a model take the app’s lock, so only one runs at a time.
- `python3 checks/test_pi.py` has Pi and Muse fix a small project, and `python3 checks/test_pi_server.py` tests Muse’s address.
- `python3 checks/test_worker.py`, `./checks/test_core.sh` and `./checks/test_downloads.sh` take a few seconds and load no model. With the app unloaded, `python3 checks/test_replies.py`, `python3 checks/test_models.py` and `python3 checks/test_stop.py` exercise the real models one at a time.

## Changing the code

| File | Contents |
| --- | --- |
| `App.swift`, `Sidebar.swift`, `Conversation.swift`, `Settings.swift` | The window, chat list and model picker, thread and message box, sheets |
| `Markdown.swift` | Reply formatting and the colours |
| `Library.swift`, `Models.swift`, `Worker.swift` | App state, saved data, the link to Python |
| `Discover.swift`, `Hub.swift`, `Downloads.swift` | The Discover page, Hugging Face search and version picking, downloads |
| `worker.py`, `recall.py`, `api.py`, `catalog.py`, `manage.py` | Running a model, keeping the open chat in memory, Muse’s address for Pi, inspecting models, installing runtimes |

Saved settings and chats are read field by field, so a new field needs a default and older files keep working. `LOADED` in `worker.py` lists the settings fixed at load. Keep it in step with `Options.loadKey` in `Models.swift`.
