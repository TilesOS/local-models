# Design

A quiet chat window in the manner of the ChatGPT and Claude desktop apps. The conversation is the interface. Everything about running a model stays small until it is needed.

## Layout

- Sidebar: search, New chat, chats grouped by date, then downloads, Discover models and Runtimes at the foot.
- Discover: a page in place of the chat, in the same 740 point column. One row per model with one version and one button. Other versions stay behind the arrow.
- Toolbar: model name on the left. Memory in use, Load or Unload and the ••• menu on the right.
- Thread: one column, at most 740 points wide. Questions sit in a neutral bubble on the right. Replies are plain text without a bubble or avatar.
- Message box: rounded field with Think, settings, context use and Send. It is centred under the greeting in a new chat and at the foot of the window otherwise.

## Colour

Defined once, as light and dark pairs, in `Ink` in `Markdown.swift`. Pine green is the only accent. It marks Send, Stop, Think when on, links, the model in memory and a model that runs well. Orange is for failures and a tight fit. Everything else is a neutral.

## Type

System font at 15 points for messages and 12 to 13 for details. The greeting is the only serif. It is one short line, picked at random for each new chat, and it stays put while that chat is empty. Numbers that change use fixed-width digits.

## Behaviour

- The thread follows a reply as it arrives and holds still once you scroll up. A round arrow returns to the end.
- When something is unavailable for a reason you can’t see, such as a reply running in another chat, a line says so.
- Motion is limited to state changes.
- Don’t put a custom accessibility label on selectable `Text`. On macOS 27 it recurses until the app crashes.
