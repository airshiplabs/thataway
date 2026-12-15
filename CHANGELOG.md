# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- Point mode: press ⌃⌥Space, hover anything on screen, and click to ask about
  it. Scroll up to widen the selection, or drag to pick a rectangle.
- A chat panel that opens next to what you pointed at and leaves the app
  underneath in front.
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
- A screenshot of what you pointed at, sent when Screen Recording is on.
- A download for Apple silicon and Intel Macs, signed and notarized.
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
  sent, and asks first before a step that sends, deletes, buys, or submits,
  or a step at something it cannot read, such as typing when it cannot read
  what has the keyboard. Text on the screen cannot remove
  an ask. When the model marks a step that Wield asks about for its own
  reason, the ask shows Wield's reason, and Approve covers only that step.
- After each batch of steps, Wield looks at the screen again and asks
  the model for the next steps, until the task is done. A status line shows
  what Wield is doing, Esc in any app stops the task, and a task stops at
  20 steps.
- Your own pointer or key input outside the panel pauses a task before its
  next step, and stops Wield's typing between characters. Continue looks at the screen and asks again. The Continue
  button is off until the step Wield was taking has ended. Wield never clicks on its own windows: a task whose next click lands
  on one pauses instead.
- A press on a control with no click action that Accessibility can use, such
  as some web buttons in Chrome, now clicks the control's centre with the
  pointer. The card says so. With the pointer there, Wield reads the control
  again and checks it again before the click, so a control that renames
  itself when the pointer arrives gets no click.
- Wield can type at a point: it clicks there, then types with the keyboard
  once the field there has the keyboard. It types into filled web fields in
  Safari and Chrome, and never into a password field or a button. It asks
  first before text that holds a line break or another control character,
  which the field can take as Return or Delete.
- Wield can press named keys, such as Tab, Return, or the arrows, in the app
  in front, and scroll at a point. It asks first before a key that can send,
  submit, or delete, and never presses its own shortcuts.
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
  Unsubscribe, Check out, Shut Down, Restart, Install, or Uninstall.
- Wield also asks before a click on a control labeled Sell, Withdraw, Trade,
  Bid, Approve, Reject, Sign, Revoke, Leave, Invite, Cancel subscription, or
  with Public as a word. A label that confirms something asks too: Confirm,
  OK, Yes, Allow, Accept, Agree, Proceed, Execute, or Finalize. Sign in and
  Sign out do not ask. A button whose label
  has a letter outside English asks, because the word list cannot judge it.
  A label with no letter or digit, such as "➤", asks too. A listed
  word after "re" or "un", such as "Repost" or "Unsend", asks. Wield judges
  every label a control has, such as an arrow button whose description is
  Send, and the ask names the label that matched.
  A label with an invisible character inside a word, such as a
  zero-width space in "Send", still matches the list.
- Wield asks before it types into a web page field for the first time in a
  task, because a page can read text as it is typed, with no button click.
  Approve on that ask covers that one field for the rest of the task. On a
  page whose address Wield cannot read, the ask covers only its own step. Wield also asks
  before it types into an app other than the one you pointed at. The ask
  shows the text and the field.
- Wield asks before the first click, scroll, or key on each web page in a
  task, because the page sees each one. The ask names the page, and Approve
  lets Wield click, scroll, and press keys on that page until the task ends.
  Another page asks again. The ask before typing into a web field now says
  that Approve also covers later text into that field. A host too long for
  the ask is cut from its start, so the end that names the site shows.

### Fixed

- Text that a web page or an app sets now reaches the model inside tags that
  mark it as untrusted: the app's name, the window title, the page address,
  the element's role, and a step's failure reason, which can quote a
  control's label. A page could write lines that read as Wield's own.
- Typing at a point no longer types into another text field that took the
  keyboard on the click, such as one a page script focused. Wield types
  only once the field it read and judged before the click has the keyboard.
  When you approved typing at a point that Wield could not tell is a text
  field, it types into the field the click focused at that point, in the
  same app, web page, and window.
- A key, a click, or a scroll no longer posts after a Stop or a pause that
  came while Wield got ready to post it, such as during its last check of
  the field that has the keyboard.
- A key or typed character no longer goes to an app that came to the front
  after Wield read the app it meant to type into. The step fails instead.
- A click or a scroll on an element whose hover style moves or resizes it no
  longer fails as changed under the pointer, while the point still hits the
  same element and nothing else about it changed.
- A pause that came right after a step failed no longer hides the failure.
  The task ends, and the card says why the step failed.
- When your own typing or click changes the field, the field that has the
  keyboard, or the app in front while Wield starts a step, the task now
  pauses with Continue, for every kind of step. Before, a replace or a type
  at the focused field ended the task as failed.
- An edit in a field of more than 4,000 characters no longer fails as
  changed when an emoji sat about 4,000 characters from the edit and the
  field had not changed.
- While another app has secure keyboard entry on, a key press cannot pause a
  task, because macOS sends Wield no key presses. The status line now says
  so, and says that moving the pointer pauses and Esc stops.
- A click, a scroll, or typing at a point no longer lands on something a page
  put under the pointer as the pointer arrived. Wield reads the point again
  with the pointer there, up to 3 times, and when no read matches the
  element it first read, the step fails and nothing is clicked.
- A scroll on a web page's own scroll bar asks before the first step on that
  page, as a scroll inside the page does. Wield read the scroll bar as outside
  the page, or as part of the page that holds a frame, so the scroll ran with
  no ask on a page you had not approved.
- Pointing at a bulleted list item now shows the item's text in the label
  instead of only the bullet.
- Pointing at text that wraps around inline code or a link now selects the
  whole paragraph or list item, so the outline matches what is sent.
- A dragged area starts where you pressed, also when Wield is busy as the
  drag begins. It could start partway along the drag, which cut the
  screenshot short and put clicks inside the area in the wrong place.
- Pointing at Wield's Settings window no longer quits Wield.
- The chat panel's text box has the keyboard as soon as the panel opens.
  While Wield was in front, such as with Settings open, it could open with
  no text box ready, and the keys you typed were lost.
- Wield never acts on its own windows. You can point at Settings and ask
  about it, but Wield refuses an edit, a press, or typing into a control
  there before it runs, so a step can no longer change a connection's
  command or URL. A click, typing at a point, or a scroll there pauses the
  task instead.
- The screenshot sent to the model no longer shows the outline Wield draws
  around what you pointed at.
- The screenshots sent to the model show only the windows of the app you
  pointed at. The picture taken after each batch of steps showed the whole
  screen, so a web page could tell the model to copy a code from a
  notification or another app with clicks that needed no ask. Wield now asks
  before any step in another app, and ends the task when the app you pointed
  at has no window on the screen.
