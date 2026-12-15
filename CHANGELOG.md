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

### Fixed

- Pointing at a bulleted list item now shows the item's text in the label
  instead of only the bullet.
- Pointing at text that wraps around inline code or a link now selects the
  whole paragraph or list item, so the outline matches what is sent.
- The chat panel now takes what you type right away. Sometimes, after dragging
  to pick a rectangle, its text field had no cursor and typing was lost.
- A dragged rectangle now starts where you pressed. On a slow or busy Mac it
  started a little way into the drag.
