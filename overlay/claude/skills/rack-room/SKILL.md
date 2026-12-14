---
name: rack-room
description: The "rack room" design system for HTML pages and artifacts — technical, datacenter-panel look (Big Shoulders Display + IBM Plex, slate/teal/amber tokens, light and dark), with components for cards, tabs, status pills, command lines, numbered steps, nested layers, animated SVG bus diagrams and hover-term tooltips. Use when the user asks for the "rack room" look/style/design system, wants a page "like the repo map", or when another skill (e.g. repo-map) says to apply it.
---

# Rack room design system

A dense, technical look: a lit control panel in a server room. Slate backgrounds, one teal accent for technical things, one amber accent for business things, condensed uppercase display headings, mono labels everywhere data lives.

Apply it exactly. Start from `tokens.css` (next to this file): paste it into the page's `<style>`, then build on the classes it defines. Paste `highlight.js` (next to this file) once in a `<script>{ ... }</script>` after the page script (section 8). Load the artifact tooling as usual (quickstart / artifact-design) when publishing an artifact; this skill only replaces the visual choices.

## 1. Foundations

- **Fonts** (Google Fonts):
  - display: "Big Shoulders Display" 600/800, UPPERCASE h1/h2 only, line-height about 1;
  - body: "IBM Plex Sans" 400/500/600;
  - mono: "IBM Plex Mono" 400/500 for labels, eyebrows, paths, chips, pills and diagram text.
  - Always give fallback stacks (see `tokens.css`).
- **Colors**: only the tokens below, never raw hex in components.

  | Token | Light | Dark | Use |
  |---|---|---|---|
  | `--bg` | `#ECEFF1` | `#0E161C` | page background |
  | `--surface` | `#FFFFFF` | `#15212A` | cards, boxes |
  | `--ink` | `#15232D` | `#E3EAEE` | text, wires |
  | `--muted` | `#586A76` | `#8DA0AC` | secondary text |
  | `--line` | `#C6D0D7` | `#283944` | borders, box strokes |
  | `--teal` | `#0F6E7D` | `#4DB4C4` | technical / network / primary accent |
  | `--amber` | `#B8600C` | `#F0A04B` | business / shares / images / prompts |
  | `--ok` | `#2A7A4B` | `#5DC28C` | done, exists |
  | `--warn` | `#9A6200` | `#E2B24E` | to do, partial |
  | `--bad` | `#B23A3A` | `#E58A8A` | missing, failing |
  | `--code-bg` | `#15232D` | `#0A1015` | command blocks, tooltips |
  | `--code-fg` | `#DDE6EB` | `#DDE6EB` | text on code-bg |

  Dark tokens go under both `@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) }` and `:root[data-theme="dark"]`. `body` has an explicit `background: var(--bg)`.
- **Type scale**: body 13.5px; h1 `clamp(36px,5.5vw,64px)`; h2 `clamp(24px,3.2vw,34px)`; eyebrows 11px mono uppercase, letter-spacing .12em, teal.
- **Layout**: wide container (max-width about 1520px), 16px side gutters on mobile, no horizontal page scroll. Cards: `--surface`, 1px `--line` border, 8px radius, no heavy shadows.

## 2. Components

- **Tab bar**: sticky at the top, routed on `#hash` with plain names (`#layers`). Mono uppercase tabs; the active one gets a teal underline. An optional filter box filters every tab.
- **List + sticky detail**: clickable list grouped by tier on the left, sticky detail panel on the right (stacked on mobile). Callouts inside the panel: left border teal (technical) or amber (business).
- **Chips**: mono, small, 1px line border, 4px radius; a selected filter chip is filled teal with surface text.
- **Status pills**: mono uppercase, 1px `currentColor` border, color `--ok` / `--warn` / `--bad`.
- **Command line**: `--code-bg` block, `--code-fg` text, an amber `$ ` prompt (or `✎ ` before a file path), a copy button. Shell commands carry `data-hl="bash"` (section 8).
- **Output block** (`pre.out`): YAML, logs, config. YAML blocks carry `data-hl="yaml"` (section 8).
- **TL;DR box** (`.tldr`): see section 6.
- **Next box** (`.next`) and **overflow list** (`details.more`): see section 7.
- **Numbered steps** (`ol.pipe`, CSS vars `--n` = columns, `--start` = counter offset): numbered circles joined by a line, lit teal one by one about 420 ms apart when the section opens, a "Replay the steps" button, a mono "who" label per step (teal / amber / muted). Vertical on mobile.
- **Nested layers**: boxes inside boxes with mono uppercase labels and chips (e.g. Terraform > Argo CD > clusters).
- **Matrix**: rows × columns grid; a filled cell (teal tint) means it exists, an empty cell is a faint dot. Clicking a cell shows and copies its value.
- **Progress bar**: 6px track in `--line`, fill in `--ok`, mono percentage label.

## 3. SVG bus diagrams

- viewBox about 820 wide, wrapped in `overflow-x:auto` with `min-width: 660px` on the SVG.
- **Boxes**: fill `--surface`, stroke `--line`, rx 6. Hub box tinted teal, special box tinted amber, inactive box dashed (`stroke-dasharray: 4 3`).
- **Bus**: thick teal line (stroke-width 5, round caps) with uppercase mono captions.
- **Wires**: `--ink`, 1.25px; flows dashed.
- **Animated packets**: `<circle r="4">` + `<animateMotion>` along a wire path, colored by meaning (teal technical, amber business, ok/bad for status).
- **Legend**: a row of colored dots with mono labels under each diagram.
- **Text fits its box**: about 8.4px per char at 14px mono, 6.3px per char at 10.5px. Check widths before placing text.
- Use the CSS variables in `fill` / `stroke` (via classes or `style`) so diagrams follow the theme.

## 4. Hover terms (optional, for explainer pages)

- A `TERMS` list (about 25–35 entries: `key`, `regex`, kind `biz` or `tech`, a 1–3 sentence explanation, optional `path`).
- A TreeWalker wraps the first occurrence per section; skip `code`, `pre`, `svg`, headings, buttons, nav, chips and pills.
- Dotted underline: teal = technical, amber = business. Add a small legend for the two colors.
- Tooltip: dark (`--code-bg`), fixed position, a "Technical" / "Business" badge and an optional "↳ path" line; opens on hover, focus and tap; hides on scroll.
- A MutationObserver (guarded against its own changes) re-annotates content rendered later.

## 5. Behavior rules

- Respect `prefers-reduced-motion`: hide packets, no transitions or step animation.
- Wrap every `localStorage` call in try/catch; the page must work without it.
- Copy buttons give feedback ("Copied") for about 1.2 s.
- Keyboard: tabs, list items and matrix cells are focusable buttons with a visible teal focus ring.

## 6. Writing: ASD-STE100 and emphasis

Source: "Deploy flow" tab of the Clearnox secrets brief, 2026-12-14. Load the `asd-ste100` skill for the full rule set.

**ASD-STE100.** Write all procedure and description text in ASD-STE100 Simplified Technical English. Apply the same rules to the French text.

- Procedural sentences: 20 words maximum. Descriptive sentences: 25 words maximum.
- One instruction per sentence. One topic per paragraph.
- Use the imperative for steps: "Build the image.", "Make sure that ...".
- Use the active voice. Name the component that does the action: "Argo CD applies the manifest."
- Use one word for one meaning. Do not use synonyms for the same thing.
- Do not use vague words: "fine", "silent bug", "watch out", "bump", "under the hood".
- Write "not" explicitly. Do not hide a negation in a verb ("avoid", "prevent") when "do not" is clearer.
- Safety notes start with the label `CAUTION:` (FR: `ATTENTION :`), in `<b class="caution">`.
- Table headers: `Step / Component / Action / Caution` for a procedure, `Change / Location / Sequence / Time` for a change matrix.
- Show an `ASD-STE100` pill at the top of each section written in STE.

**Emphasis for fast reading (ADHD-friendly).** Emphasis goes on top of the STE text. It does not change the words. Styles are in `tokens.css`.

- **TL;DR box** at the top of each long section: 3 to 4 bullets, the facts to keep if the reader reads nothing else.
- `<b>` on: component names when they are the subject, action verbs in steps, negations ("does **not**"), the key number or time.
- `<i>` (muted colour) on: consequences, references to other sections, alternatives. The reader can skip italic text.
- `<mark>` on the single most important sentence of a block. **One mark per block, maximum.** If everything is marked, nothing is.
- `CAUTION:` / `ATTENTION :` labels in the "bad" colour (`.caution`).
- No emoji.

```html
<div class="tldr"><div class="tldr-h">TL;DR</div>
  <ul data-l="en"><li><b>Git</b> keeps the <i>structure</i>. <mark>Only ESO joins the two.</mark></li></ul>
  <ul data-l="fr"><li><b>Git</b> garde la <i>structure</i>. <mark>Seul ESO assemble les deux.</mark></li></ul>
</div>
```

## 7. Page shape for an ADHD reader

Adapted from the `i-have-adhd` skill (ayghri/i-have-adhd): the same rules, applied to a page instead of a chat reply. The reader has a small working memory, finds it hard to start, and needs visible progress.

1. **Lead with the action.** The first line of each tab or long section is what the reader does or must know: a command, a decision, a path. Context comes after.
2. **Number multi-step work.** Use `ol.pipe`. Each step is one bounded action. Use the fewest steps that work; fold trivial steps into the previous one.
3. **End with one next action.** Each tab ends with a `.next` box: one action the reader can do in under 2 minutes (a command to run, a file to open).
4. **Keep tangents out of the steps.** Put a side issue in a separate "Separately" or open-items block, after the main content.
5. **Show the state.** The hero or the tab bar shows where the work is: "Step 3 of 5", status pills, a progress bar. Do not ask the reader to remember a value from another tab: repeat it where it is used.
6. **Give specific time estimates.** "About 15 min if the tests exist, half a day if not". Not "some work". Label each one as an estimate.
7. **Make wins visible.** A "What works now" block with `--ok` pills and a command to try it. Do not bury done items in prose.
8. **State errors as cause and fix.** `file:line`, expected value, actual value, cause, fix. No "Oops" and no "There seems to be a problem".
9. **Cap visible lists at 5 items per group.** Rank them, most relevant first. Put the rest in a `<details class="more">` below. This changes the display only: keep every relevant item on the page.
10. **No preamble, no recap, no closing phrase** in page text ("In this section we will...", "As we saw above...").

**First and last line test**: for each tab, a reader who reads only the first line and the `.next` box knows what is true now and what to do next.

```html
<div class="next"><div class="next-h">NEXT</div>
  <p data-l="en"><b>Run</b> <code>make plan</code> and <b>check</b> that the plan shows <mark>0 to destroy</mark>.</p>
  <p data-l="fr"><b>Lancez</b> <code>make plan</code> et <b>vérifiez</b> que le plan affiche <mark>0 to destroy</mark>.</p>
</div>
```

## 8. Code blocks: syntax highlighting

- Every YAML block: `<pre class="out" data-hl="yaml">`. Every shell command: `<div class="cmd" data-hl="bash">`.
- Highlighted blocks use the dark code background in both themes.
- A YAML block can start with a `$ command` line: it is highlighted as bash with a prompt.
- Template placeholders `{{ .X }}` are highlighted in amber, also inside strings.
- No external library. Paste `highlight.js` once, in `<script>{ ... }</script>`, after the page script. It reads `textContent`, so write the block as plain escaped text.
- Token colours are in `tokens.css`. They are readable on `--code-bg` in light and dark themes.

| Class | Token |
|---|---|
| `tk-k` | YAML key |
| `tk-s` | string |
| `tk-c` | comment |
| `tk-t` | `{{ }}` placeholder |
| `tk-n` | number, bool, null |
| `tk-p` | `---`, `\|`, pipes, `&&`, prompt |
| `tk-f` | CLI flag |
| `tk-v` | `$VAR`, `$(` |
| `tk-x` | command name |

## 9. Checklist before publish

- [ ] Each long section has a TL;DR box (3 to 4 bullets).
- [ ] Maximum one `<mark>` per block.
- [ ] Steps use the imperative, 20 words maximum per sentence.
- [ ] All YAML and shell blocks have `data-hl`.
- [ ] Each tab starts with the action or the answer, and ends with one `.next` box.
- [ ] The current state (step, pills or progress) shows without scrolling.
- [ ] Estimates are specific and labelled; visible lists have 5 items or fewer per group.
- [ ] No preamble, recap or closing phrase.
- [ ] No emoji. EN and FR versions both updated.
