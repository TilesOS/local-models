<!-- impeccable:product-schema 1 -->
# Local Models
## Platform
Native macOS on Apple silicon.
## Stack
SwiftUI with an offline Python worker and the existing on-device inference engines.
## Users
Tyler uses one 48 GiB Mac to chat with a variety of downloaded models and occasionally open Pi in a project.
## Product Purpose
Find and download a model that suits the Mac, select it, start or resume a conversation and release memory in one window. Preserve the options that affect how each model runs.
## Positioning
A single local front end to the existing installations in Documents/Agents.
## Operating Context
Chat comes first. Pi runs in Terminal for Flint and Inkling. Chats persist on the Mac between launches.
## Capabilities and Constraints
Keep Flint's rec profile, Inkling's bundled Ollama, Qwen4's custom llama.cpp and the six MLX checkpoints. Exclude boop-agent and the separate Llama cache. Only load one model at a time.
## Evidence on Hand
Existing launch scripts, local model configs and the MLX migration manifest provide the model names and runtimes. Sizes are disk usage.
## Product Principles
Go online only when asked, and never with a conversation. Keep model switching predictable. Show when memory is in use. Preserve each conversation's model. Make running a coding agent a deliberate choice.
