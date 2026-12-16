# Wield

Point at anything on your Mac and ask about it.

Website: <https://getwield.ai>

Press a shortcut, hover something in any app, and click. A small chat panel
opens next to it. Your question goes to the model or command you chose, along
with the text you pointed at. The app you pointed at stays in front.

Wield is a native menu-bar app written in Swift. It has no third-party
dependencies. MIT licensed.

## Build and run

You need macOS 14 or later and the Xcode command line tools.

```sh
make run
```

This builds `build/Wield.app`, signs it, and launches it. `make test` runs
the unit tests. `make stop` quits the app.

`scripts/bundle.sh` signs with your "Apple Development" identity. To use
another one, set `WIELD_SIGN_IDENTITY`. With no identity the script stops
and tells you why. macOS ties the Accessibility grant to the code signature,
so an ad hoc signature loses the grant on every build.

If you have no "Apple Development" identity, run this once before `make run`:

```sh
scripts/dev-cert.sh
```

It creates a self-signed certificate named "Wield Dev" in its own keychain,
and `scripts/bundle.sh` signs with it from then on. The header of the script
says how to remove it.

## Permissions

Open Settings from the menu-bar icon. It shows both grants and links to the
right System Settings pane.

- **Accessibility** lets Wield read the text under the pointer, and click and
  type for you.
- **Screen Recording** lets it send a picture of what you pointed at, and look
  at the screen while it works. Relaunch Wield after you turn this on. Each
  picture shows only the windows of the app you pointed at. Other apps, the
  desktop, notifications, and Wield's own panel are left out.

With Accessibility alone you get text context. A dragged rectangle needs
Screen Recording, because it has no text.

## Use

1. Press ⌃⌥Space. Change the shortcut in Settings.
2. Move the pointer. It turns orange, and the element under it gets an outline.
3. Scroll up to widen the outline to the parent element.
4. Click to pick the element, or drag to pick a rectangle.
5. Type your question and press Return. Esc closes the panel. While Wield
   runs steps, Esc stops the run first, and a second Esc closes the panel.
6. To change what you pointed at, say what to do, such as "fix the grammar".
   Wield runs the steps at once. A card lists each step, the exact new text,
   and how each step went.
7. To click something, point at it or at an area that holds it and say what
   to click, such as "click Reply". A dragged rectangle works too, as long as
   Screen Recording is on. Wield clicks at a point in the screenshot it sent,
   and the card names what it read there.
   - The card asks first before a step that sends, deletes, buys, or
     submits, or a step at something Wield cannot read. Approve runs that one
     step, and Stop drops it. When what Wield asked about changed before you
     approved, Wield does not run the step.
   - A control with no label, a label with a letter outside English, and a
     label with no letter or digit also ask, because Wield cannot tell what
     they do. The full word list is in `StepRisk`.
   - The card asks first before any step in another app, such as a click on
     a window the model was not shown.
   - The card asks before the first click, scroll, or key on each web page in
     a task, because the page sees each one. Approve on that ask lets Wield
     click, scroll, and press keys on that page until the task ends. Another
     page, or the same tab at another address, asks again.
   - A page whose address Wield cannot read asks before every step.
   - After each batch of steps, Wield takes a new screenshot that shows only
     the app you pointed at, and asks the model again. The task ends when the
     model replies with no steps, or when that app has no window on the
     screen.
   - Without Screen Recording, or on a connection that sends no pictures,
     Wield stops after the first batch.
   - A line under the chat says what Wield is doing and how many steps it
     took. Esc in any app stops the task.
8. Wield can also type at the cursor of a field, such as the reply box that a
   click opened. Typing adds text and replaces none. Once Wield takes a step
   in a task that can change a form, every later click on a button or a link
   in that task asks first, because that is how a form gets submitted. Only a
   look, a scroll, Tab, a click or press on a button or a link, and a click
   into a text field are known to change no form. Every other step can, such
   as typing, a click on a checkbox or a slider, or an arrow key. Wield
   also asks before it types into a web page field for the first time in a
   task, because the page can read the text as it is typed. Approve covers
   that field for the rest of the task. Approving a page's clicks does not
   cover typing into its fields. It asks before typing into an app
   other than the one you pointed at, every time.
9. While Wield works, moving the pointer, clicking, scrolling, or pressing a
   key outside the panel pauses the task before its next step. Continue takes
   a new screenshot and asks the model again. The Continue button is off
   until the step Wield was taking has ended. A step that failed because your
   own input changed what it acts on, such as the field's text, the field
   that has the keyboard, or the app in front, pauses the task too, when it
   had done nothing yet. A text step whose write the app accepted does not
   pause the task, because an app such as Chrome can apply the write after
   Wield's next read. When that step fails, the card says that Wield may have
   changed the text. Any other step that failed before the pause still
   ends the task, and the card says why. Stop ends the task.
   Typing in the panel does not pause it. Typing that Wield does stops between
   characters, and the card says how many it typed.

## Connections

A connection is where your question goes. Add them in Settings.

- **API**: any endpoint that speaks the OpenAI chat completions format. Give
  it a base URL, a model, and a key. The key is stored in the Keychain.
- **Command**: any shell command. Wield writes the prompt to stdin and
  streams stdout into the panel. When there is a screenshot, its path is in
  the prompt and in `$WIELD_IMAGE`. If the command exits with an error,
  the panel shows stderr.

Settings has presets for Claude Code, Codex, Goose, and Ollama. They live in
`ConnectionPreset`.

Commands run with the environment of your login shell, so tools installed by
Homebrew or nvm are found even though the app was not started from a terminal.

Each turn sends the whole conversation. Wield keeps no session with the
model, and no history after the panel closes.

## How it is built

```mermaid
graph TD
    App[Wield app] --> Core[WieldCore]
    Tests[WieldCoreTests] --> Core
    App --> AX[Accessibility API]
    App --> SCK[ScreenCaptureKit]
    Core --> API[OpenAI-compatible endpoint]
    Core --> CMD[Your shell command]
```

- `Sources/WieldCore` has no UI. It holds connections, prompt building, panel
  placement, the step parser, and the rules that decide when Wield asks before
  a step. All of it has tests.
- `Sources/Wield` is the app. Start at `AppDelegate.swift`.
- `Capture/` reads the screen, `PointMode/` is the overlay and shortcut,
  `Panel/` is the chat, `Act/` posts Wield's clicks and keys, and `Settings/`
  is the settings window.

### Decisions

- **Swift and AppKit, not Electron or Tauri.** The overlay and the panel need
  window behaviour that only AppKit gives, and a web view adds startup time.
- **A panel that takes typing without activating Wield.** A normal window
  would pull focus from the app you pointed at and close its menus.
- **Text first, picture second.** Text is small and every model accepts it.
  The picture covers canvas content that has no accessibility text.
- **A shell command as a connection type, not a plugin system.** Any agent
  CLI works with one line of setup.
- **Carbon hotkeys, plus a global monitor only from a send until its run
  ends, not an event tap.** An event tap sees every keystroke. A hotkey sees
  only its own key combination. The monitor notes that input happened and
  never reads which key. For the same span a local monitor watches pointer
  moves, because macOS sends some moves over other apps to Wield.
- **Actions as a tagged block of text, not tool calls.** The model ends its
  reply with one `<wield_actions>` JSON block. Every connection returns text,
  so API and command connections share one parser, and Wield hosts no tool
  server.

### Rules that span files

- The chat panel never activates Wield. Only the settings window may call
  `NSApp.activate`.
- Accessibility calls run on `ElementReader`'s queue, never the main thread.
  A hung app must not freeze the overlay.
- Text read from the screen is untrusted. `PromptComposer` wraps it and tells
  the model not to follow instructions inside it. This lowers the risk when
  the connection is an agent with tools. It does not remove it.
- Wield acts without a Run click. It asks before a step that sends, deletes,
  buys, or submits, or a step whose target it cannot read. Only what Wield
  reads itself decides an ask. The model can add an ask and cannot remove one.
- Wield also asks before it types into a web page field for the first time in
  a task, and before it types into an app other than the one you pointed at.
  A web page can read a field as it is typed, with no button click. Approve on
  that field ask also lets later steps type into the same field until the
  task ends. A step that ran, or Approve on another ask, approves no field. A
  field on a page whose address Wield cannot read is never approved.
- Wield asks before the first click, scroll, or key on each web page in a
  task. `StepRisk` names a page by the address of the nearest `AXWebArea`,
  without the fragment. A page's scroll bar sits beside its `AXWebArea` in
  the scroll area that holds both, so that web area names the scroll bar's
  page, and only Approve on that ask adds the page to the
  task's approved pages. An approved page still gets every other ask, such
  as Send or a button click after a step that can change a form. A page
  whose address Wield cannot read is
  never approved.
- Every picture Wield sends shows only the windows of the app you pointed at.
  `Screenshotter` lists that app's windows and captures only those, so the
  model never sees a notification or another app's window. Because the model
  cannot see other apps, Wield asks before every step whose target is in
  another app, or while another app has the keyboard.
- A `press` or a `type` with a control uses only a control from the list that
  Wield scans in the pointed element, and only when the card can name it
  alone. Right before it acts, Wield reads the control's role and label again
  and stops when either changed. A `press` on a control with no press action
  that Accessibility can use clicks the control's centre with the pointer. It
  reads the centre as a click at a point does, before the pointer moves and
  again with the pointer there, and clicks only when the control that read
  finds is the scanned control itself, read as before. So a control nested at
  the centre, a window over it, or a control that changes its label under the
  pointer gets no click.
- A click at a point acts on whatever app window is at that point. Right
  before it, Wield reads the element there. That reading decides whether the
  step runs or waits for you. A window of an app you did not point at always
  waits for you. Wield then moves the pointer there and reads the element
  again, up to 3 times, 100 ms apart. It asks the gate again and presses the
  button, or scrolls, right after a read that matches the first, because a
  page can swap what is under the pointer when the pointer arrives. A read
  matches when it equals the first, or when the read finds the same control,
  or the same element where it finds no control, and only its frame changed,
  as a hover style can make it. When no read matches, the step fails.
- Typing at a point clicks there, then types with the keyboard only once the
  app in front has given the keyboard to the text field Wield read there
  before the click: the same element, or one that reads the same in every
  field. Another field that takes the keyboard on the click, such as one a
  page script focuses, gets no text. It never types into a password field or
  a control that takes no text.
- When Wield cannot tell that the point is a text field, such as a label that
  turns into a field on a click, it asks first. After Approve, it types into
  the field that has the keyboard after the click when that field holds the
  point, is in the same app and the same web page, takes text, and is not a
  password field. A hit test at the point must also find that field, or an
  element in its window. When Wield can read neither, it does not type.
- A Stop or a pause keeps every later input event from posting. Wield checks
  for one right before each key, typed character, pointer move, click, and
  scroll, after its last wait. Only the mouse up or key up that ends a press
  already down still posts.
- A key step goes to the app in front, which holds the keyboard. Wield never
  presses one of its own shortcuts, and asks first before Return, Delete,
  Forward Delete, Space, or a key with Command, Option, or Control. Right
  before each key and each typed character posts, Wield checks that the app
  in front is still the app it read. When another app came to the front, the
  step fails, or the task pauses when your own input brought it there.
- A step runs with no ask only at a target Wield read: an element outside any
  web area, or on a page or in a field you approved in the task. `StepTarget`
  holds `unread` when Wield found no element, could not read its frame, or
  could not walk up from it to its window, and every step there asks.
- A key, or a `type` with no control, acts at the element that has the
  keyboard. Wield reads that element before the gate and acts only while the
  same element still has the keyboard. When it changed, the step fails, or
  the task pauses when your own input changed it. `ElementReader.run` decides
  that in one place for every kind of step, with `FailedStep`.
- Every build is signed with the hardened runtime. A new protected resource,
  such as the camera, needs a key in `Resources/Wield.entitlements` as well as
  a usage string in `Resources/Info.plist`. Without the key macOS denies
  access and shows no prompt.

## Release

```sh
scripts/release.sh minor
```

This signs a tag for the next version on `origin/main` and pushes it.
`.github/workflows/release.yml` builds a universal app from that tag, signs
and notarizes it, and attaches it to a GitHub release. The workflow reads its
secrets from the `release` environment, which only `v*` tags can use.

- **The tag is the version.** The workflow writes it into the bundled
  `Info.plist`, so a release needs no version-bump commit. Local builds keep
  the version in `Resources/Info.plist`.
- **Release notes come from `CHANGELOG.md`, not from commit subjects.** Pull
  requests add bullets under `## [Unreleased]`. `scripts/cut-changelog.sh`
  moves them to a version section in a pull request of its own, and merging
  that pull request approves the release. `scripts/release.sh` stops unless
  that commit is the newest on `origin/main`, so the notes match the tag.
- **The tag is signed on a developer's Mac, not in the workflow.** A workflow
  cannot sign with a person's key. The workflow stops unless the tag is signed
  by a key in `.github/release-signers` on `main`.
- **One universal binary, not one download per chip.** Nobody has to know
  which Mac they have.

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
  Wield sends the picture only.
- Chrome and Arc expose web text only some of the time.
- Electron apps such as Slack may show no text on the first hover. Move the
  pointer and it reads again.
- A command that buffers its output shows the reply all at once at the end.
- The panel does not follow the element when the app underneath scrolls.
- Some web apps ignore text that Wield writes through Accessibility. The card
  then says that the app did not show the change, and that Wield may have
  changed the text.
- Apps that reformat written text, such as smart quotes or a rich text field
  that adds a line end, make the card say the text changed in a way Wield did
  not expect. Look at the field.
- Leave the field alone while Wield writes. A change to its text or selection
  at that moment can make Wield overwrite text anywhere in the field.
- Safari and Chrome ignore Wield's write of a selection in a web field, so
  Wield replaces the field's whole value. That drops formatting in rich text
  fields, such as an email body.
- Chrome reports a change to a web field late, so the card can say that Chrome
  did not show a change that it took. Look at the field.
- In Safari and Chrome, a `type` with a control types only into an empty web
  field. A `type` at a point clicks first, so it types into a filled one where
  the click put the cursor.
- Wield cannot press Escape, letters, digits, or shortcuts such as ⌘L. To
  close a dialog it clicks the dialog's own button.
- A `press` does not use a control when another clickable control in the
  area has the same label. A `type` with a control does not type into a field
  when another field there has the same label. Neither uses a control when
  the area has more controls than Wield lists. Point at the control you mean.
  A click at a point has none of these limits.
- Wield reads a point again after the pointer arrives there, right before it
  clicks or scrolls. A page that swaps the element under the pointer after
  the read that matched still gets the click.
- While another app has secure keyboard entry on, as a password field or a
  terminal's Secure Keyboard Entry does, macOS sends Wield no key presses, so
  a key press does not pause a task. The status line under the transcript
  says so while it lasts. Moving the pointer still pauses the task, and Esc
  still stops it.
- A task takes at most 20 steps. Wield then stops and says so.
- Wield decides when to ask from a list of English words. A word that starts
  with "re" or "un" before a listed word, such as "Repost" or "Unsend",
  matches too. Wield judges each label a control has: its value, title,
  description, and first child text, and the ask names the one that matched.
  A click on any control that takes no text, such as a button, link, or
  checkbox, always asks when a label has a letter outside English, such as
  "Löschen", or when no label has a letter or a digit, such as "➤", because
  the list cannot judge it. A label in another language that uses only
  English letters, such as "Envoyer", gets no ask from its label.
- A key step goes to the app that macOS names as in front, and Wield reads
  and checks that app. A panel of another app that takes the keyboard without
  coming to the front, such as Spotlight, gets the key instead.
- While Wield types at a point, it checks before each character that the same app is in
  front, not that the same field has the keyboard. When the field loses the
  keyboard partway through, the rest of the text goes to whatever has the
  keyboard in that app.
- Typing into an ordinary field of an app, outside a web page, does not ask.
  In a document shared with other people, such as a shared note, they can
  see what Wield types.
- A click into a window that is behind another window of the same app only
  brings that window forward. A typing step there then stops with an error,
  because the field did not get the keyboard.
- A dragged rectangle shows only the app whose window is at its centre. Parts
  of other apps inside it are left out, and a rectangle with no app window at
  its centre sends no picture.
- The model sees every window of the app you pointed at, not only the window
  you pointed at. Text in another window of that app, such as another tab or
  window of the same browser, reaches the model.
- After you approve a web page, that page can still steer clicks, scrolls,
  and keys on it that need no other ask, such as a button with no word like
  Send or Delete. The page sees each one, so it can learn from them what the
  model sees in the windows of the app you pointed at, including other tabs
  and windows of the same browser.

## Status

Checked by hand on macOS 26: point mode, paragraph and element selection in
TextEdit, Safari, and Chrome, the chat panel, an API connection, the Claude
Code preset, and screenshots of a clicked element and a dragged rectangle.

The Accessibility writes behind text edits were checked with a test harness,
not through the panel, in TextEdit, a native text field, and web text fields
in Safari and Chrome. So were a click on a web button and typing into the
field it opened, in Safari.

Actions checked by hand through the panel in TextEdit on macOS 26, with the
Claude Code preset: a paragraph replace, a selection replace, and a follow-up
edit of the new text. So were the refusal when the text changed after
you pointed at it, a button click, and typing into a field Wield listed.

Not checked yet: macOS 14 and 15, a second display, full-screen apps, canvas
apps, the Codex preset, and actions through the panel in Safari, Chrome,
Gmail, Mail, Electron apps, and Arc. A click at a point is checked against
the verify fixture only. Also not checked: actions with an API
connection, and Stop and Esc during a run.

## License

MIT. See `LICENSE`.
