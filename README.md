# Thataway

Point at anything on your Mac and ask about it.

Website: <https://thataway.ai>

Press a shortcut, hover something in any app, and click. A small chat panel
opens next to it. Your question goes to the model or command you chose, along
with the text you pointed at. The app you pointed at stays in front.

![Pointing at a paragraph in TextEdit and asking what it says](docs/demo.gif)

The reply in the recording is from Claude Code. The waits are cut.

Thataway is a native menu-bar app written in Swift. It has no third-party
dependencies. MIT licensed.

## Build and run

You need macOS 14 or later and the Xcode command line tools.

```sh
make run
```

This builds `build/Thataway.app`, signs it, and launches it. `make test` runs
the unit tests. `make stop` quits the app.

`scripts/bundle.sh` signs with your "Apple Development" identity. To use
another one, set `THATAWAY_SIGN_IDENTITY`. With no identity the script stops
and tells you why. macOS ties the Accessibility grant to the code signature,
so an ad hoc signature loses the grant on every build.

If you have no "Apple Development" identity, run this once before `make run`:

```sh
scripts/dev-cert.sh
```

It creates a self-signed certificate named "Thataway Dev" in its own keychain,
and `scripts/bundle.sh` signs with it from then on. The header of the script
says how to remove it.

## Permissions

Open Settings from the menu-bar icon. It shows both grants and links to the
right System Settings pane.

- **Accessibility** lets Thataway read the text under the pointer.
- **Screen Recording** lets it send a picture of what you pointed at. Relaunch
  Thataway after you turn this on.

With Accessibility alone you get text context. A dragged rectangle needs
Screen Recording, because it has no text.

## Use

1. Press ⌃⌥Space. Change the shortcut in Settings.
2. Move the pointer. An orange ring marks it, and the element under it gets an outline.
3. Scroll up to widen the outline to the parent element.
4. Click to pick the element, or drag to pick a rectangle.
5. Type your question and press Return. Esc closes the panel.

## Connections

A connection is where your question goes. Add them in Settings.

- **API**: any endpoint that speaks the OpenAI chat completions format. Give
  it a base URL, a model, and a key. The key is stored in the Keychain.
- **Command**: any shell command. Thataway writes the prompt to stdin and
  streams stdout into the panel. When there is a screenshot, its path is in
  the prompt and in `$THATAWAY_IMAGE`. If the command exits with an error,
  the panel shows stderr.

Settings has presets for Claude Code, Codex, and Ollama. They live in
`ConnectionPreset`.

Commands run with the environment of your login shell, so tools installed by
Homebrew or nvm are found even though the app was not started from a terminal.

Each turn sends the whole conversation. Thataway keeps no session with the
model, and no history after the panel closes.

## How it is built

```mermaid
graph TD
    App[Thataway app] --> Core[ThatawayCore]
    Tests[ThatawayCoreTests] --> Core
    App --> AX[Accessibility API]
    App --> SCK[ScreenCaptureKit]
    Core --> API[OpenAI-compatible endpoint]
    Core --> CMD[Your shell command]
```

- `Sources/ThatawayCore` has no UI. It holds connections, prompt building,
  and panel placement. All of it has tests.
- `Sources/Thataway` is the app. Start at `AppDelegate.swift`.
- `Capture/` reads the screen, `PointMode/` is the overlay and shortcut,
  `Panel/` is the chat, `Settings/` is the settings window.

### Decisions

- **Swift and AppKit, not Electron or Tauri.** The overlay and the panel need
  window behaviour that only AppKit gives, and a web view adds startup time.
- **A panel that takes typing without activating Thataway.** A normal window
  would pull focus from the app you pointed at and close its menus.
- **Text first, picture second.** Text is small and every model accepts it.
  The picture covers canvas content that has no accessibility text.
- **A shell command as a connection type, not a plugin system.** Any agent
  CLI works with one line of setup.
- **Carbon hotkeys, not an event tap.** An event tap sees every keystroke.
  A hotkey sees only its own key combination.

### Rules that span files

- The chat panel never activates Thataway. Only the settings window may call
  `NSApp.activate`.
- Accessibility calls run on `ElementReader`'s queue, never the main thread.
  A hung app must not freeze the overlay.
- Text read from the screen is untrusted. `PromptComposer` wraps it and tells
  the model not to follow instructions inside it. This lowers the risk when
  the connection is an agent with tools. It does not remove it.

## Speed

Measured on one Mac running macOS 26, with `OSSignposter` (see `Log.swift`).

| Step | Median | Target |
| --- | --- | --- |
| Shortcut to overlay visible | 12 ms | under 50 ms |
| Click to input ready | 22 ms | under 100 ms |

Time to the first word of a reply depends on the connection. Hover read time
has not been measured yet.

## Limits

- Canvas content such as the Google Sheets grid or Figma has no text.
  Thataway sends the picture only.
- Chrome and Arc expose web text only some of the time.
- Electron apps such as Slack may show no text on the first hover. Move the
  pointer and it reads again.
- A command that buffers its output shows the reply all at once at the end.
- The panel does not follow the element when the app underneath scrolls.

## Status

Checked by hand on macOS 26: point mode, paragraph and element selection in
TextEdit, Safari, and Chrome, the chat panel, an API connection, the Claude
Code preset, and screenshots of a clicked element and a dragged rectangle.

Not checked yet: macOS 14 and 15, a second display, full-screen apps, canvas
apps, and the Codex preset.

## License

MIT. See `LICENSE`.
