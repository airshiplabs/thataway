# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- Point mode: press ⌃⌥Space, hover anything on screen, and click to ask about
  it. Scroll up to widen the selection, or drag to pick a rectangle. A drag
  starts where you pressed, also when Wield is busy as the drag begins.
- A chat panel that opens next to what you pointed at and leaves the app
  underneath in front. Its text box has the keyboard as soon as the panel
  opens, also while Wield is in front, such as with Settings open.
- The selection stays outlined while the chat panel is open.
- A shortcut for asking without pointing.
- Point mode starts with text you already selected highlighted, so one click
  asks about it.
- Speech input, with a toggle between typing and speaking.
- API connections for any endpoint that speaks the OpenAI chat completions
  format.
- Command connections that send the prompt to any shell command, with presets
  for Claude Code, Codex, Goose, and Ollama.
- The connection's provider and model shown in the chat box.
- A screenshot of what you pointed at, sent when Screen Recording is on. It
  does not show the outline Wield draws around what you pointed at.
- A download for Apple silicon and Intel Macs, signed and notarized.
- Text that a web page or an app sets reaches the model inside tags that mark
  it as untrusted: the app's name, the window title, the page address, the
  element's role, and a step's failure reason, which can quote a control's
  label.
- Wield can change the text you point at. Ask for an edit, such as "fix the
  grammar", and a card under the reply shows the exact new text and how each
  step went. Stop or Esc halts a run between steps, and the card says how far
  it got. A follow-up request in the same panel edits the new text. When the
  field changed after you pointed at it, by you or by an earlier step, the
  edit does not run, also when the field was empty. When a step fails after
  the app accepted Wield's write, the card says that Wield may have changed
  the text.
- Wield can click a button, link, or other control inside what you point at,
  such as Reply in an email. The card names the control by its kind and
  label.
- Wield acts without a Run click. It can click anywhere in the screenshot it
  sent. It asks first before a step that sends, deletes, buys, or submits,
  or a step at something it cannot read, such as typing when it cannot read
  what has the keyboard. Text on the screen cannot remove an ask. When the
  model marks a step that Wield asks about for its own reason, the ask shows
  Wield's reason, and Approve covers only that step.
- Before a click, a scroll, or typing at a point, Wield moves the pointer
  there and reads the point again, up to 3 times. It acts only after a read
  that matches the element it first read, so it never clicks something a page
  put under the pointer as the pointer arrived. When no read matches, the step
  fails and nothing is clicked. A hover style that only moves or resizes the
  element still matches.
- After each batch of steps, Wield looks at the screen again and asks the
  model for the next steps, until the task is done. A status line shows what
  Wield is doing, Esc in any app stops the task, and a task stops at 20
  steps.
- Every screenshot sent to the model shows only the windows of the app you
  pointed at. Wield asks before any step in another app. The task ends when
  the app you pointed at has no window on the screen.
- Your own pointer or key input outside the panel pauses a task before its
  next step, and stops Wield's typing between characters. Continue looks at
  the screen and asks again. The Continue button is off until the step Wield
  was taking has ended.
- When your own typing or click changes the field, the field that has the
  keyboard, or the app in front while Wield starts a step, the task pauses
  with Continue, for every kind of step. A step that failed for another
  reason right before a pause still ends the task, and the card says why.
- A Stop or a pause keeps every later key, click, and scroll from posting,
  also one that comes during Wield's last check before it posts.
- While another app has secure keyboard entry on, macOS sends Wield no key
  presses, so a key press cannot pause a task. The status line says so, and
  says that moving the pointer pauses and Esc stops.
- You can point at Wield's Settings window and ask about it. Wield never acts
  on its own windows. It refuses an edit, a press, or typing into a control
  there before it runs, so a step cannot change a connection's command or
  URL. A click, typing at a point, or a scroll there pauses the task.
- A press on a control with no click action that Accessibility can use, such
  as some web buttons in Chrome, clicks the control's centre with the
  pointer. The card says so. With the pointer there, Wield reads the control
  again and checks it again before the click, so a control that renames
  itself when the pointer arrives gets no click.
- Wield can type at a point: it clicks there, then types with the keyboard
  once the field there has the keyboard. It types into filled web fields in
  Safari and Chrome, and never into a password field or a button. It asks
  first before text that holds a line break or another control character,
  which the field can take as Return or Delete.
- Typing at a point types only once the field Wield read and judged before
  the click has the keyboard. Another field that takes the keyboard on the
  click, such as one a page script focused, gets no text. When you approve
  typing at a point that Wield cannot tell is a text field, it types into the
  field the click focused at that point, in the same app, web page, and
  window.
- Wield can press named keys, such as Tab, Return, or the arrows, in the app
  in front, and scroll at a point. It asks first before a key that can send,
  submit, or delete, and never presses its own shortcuts. A key or a typed
  character goes only to the app Wield read. When another app came to the
  front, the step fails.
- Approve on the card runs the one step Wield asked about. When its target
  changed while Wield waited, the step does not run.
- Wield can click inside a rectangle you drag. Edits and clicks on a listed
  control still need you to point at one element.
- Wield can type at the cursor of a field, such as the reply box that a click
  opened. When Wield asks first, Approve types into that field. When another
  element took the keyboard after Wield read it, Wield does not type or press
  the key.
- Once Wield takes a step in a task that can change a form, every later click
  on a button or a link in that task asks first. Only a look, a scroll, Tab,
  a click or press on a button or a link, and a click into a text field are
  known to change no form. Every other step can, such as typing, a click on
  a checkbox or a slider, or an arrow key on a slider or a number field. A
  button click does not end it.
- Wield asks before a click on a control labeled Don't Save, Replace, Merge,
  Unsubscribe, Check out, Shut Down, Restart, Install, Uninstall, Upload,
  Overwrite, Reset, Revert, Restore, Wipe, Destroy, Purge, Terminate, Roll
  back, Log out, Log off, Sign out, Deactivate, Close account, or Make
  private, or with Report, Forward, Tweet, Deploy, Promote, Grant, or
  Disconnect as a word.
- Wield also asks before a click on a control labeled Sell, Withdraw, Trade,
  Bid, Approve, Reject, Sign, Revoke, Leave, Invite, Cancel subscription, or
  with Public as a word. Sign in does not ask.
- A label that confirms something asks too: Confirm, OK, Yes, Allow, Accept,
  Agree, Proceed, Execute, or Finalize.
- A listed word after "re" or "un", such as "Repost" or "Unsend", asks. A
  label with an invisible character inside a word, such as a zero-width space
  in "Send", still matches the list.
- A button whose label has a letter outside English asks, because the word
  list cannot judge it. A label with no letter or digit, such as "➤", asks
  too.
- Wield judges every label a control has, such as an arrow button whose
  description is Send. The ask names the label that matched.
- Wield asks before it types into a web page field for the first time in a
  task, because a page can read text as it is typed, with no button click.
  Approve on that ask covers that one field for the rest of the task, and the
  ask says so. On a page whose address Wield cannot read, the ask covers only
  its own step. Wield also asks before it types into an app other than the
  one you pointed at. The ask shows the text and the field.
- Wield asks before the first click, scroll, or key on each web page in a
  task, because the page sees each one. A scroll on a page's own scroll bar
  counts as a step on that page. The ask names the page, and Approve lets
  Wield click, scroll, and press keys on that page until the task ends.
  Another page asks again. A host too long for the ask is cut from its start,
  so the end that names the site shows.

### Fixed

- Pointing at a bulleted list item now shows the item's text in the label
  instead of only the bullet.
- Pointing at text that wraps around inline code or a link now selects the
  whole paragraph or list item, so the outline matches what is sent.
