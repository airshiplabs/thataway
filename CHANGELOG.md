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
  grammar", and a card under the reply shows the exact new text. Nothing
  changes until you click Run, and Cancel drops the change. Stop or Esc
  halts a run between steps, and the card says how far it got. A follow-up
  request in the same panel edits the new text.
- Wield can click a button, link, or other control inside what you point at,
  such as Reply in an email. The card names the control by its kind and
  label, and Wield clicks it only after you click Run.
- Wield can type at the cursor of a field, such as the reply box that a click
  opened. Before a click that comes after Wield typed into a field it found
  while running, the card waits until you look at the app and click Continue.

### Fixed

- Pointing at a bulleted list item now shows the item's text in the label
  instead of only the bullet.
- Pointing at text that wraps around inline code or a link now selects the
  whole paragraph or list item, so the outline matches what is sent.
