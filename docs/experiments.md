# Experiments worth trying

Design directions that are not settled. Each entry says what the change is,
what it would buy, what it would cost, and how to find out cheaply. The
architecture itself (Visual Studio keeps the editor, nvim is the brain, a
mirrored buffer between them, keys routed by a locally cached mode) is not up
for debate here: it is the same shape as vscode-neovim, and its known pain
points are inherent to the approach rather than to this implementation. See
"Considered and rejected" at the end for the alternatives that were weighed.

## Insert mode through nvim

**Today.** Insert mode passes through to Visual Studio untouched, so
IntelliSense, snippets and brace completion keep working. nvim never sees the
typed text as keys; it learns of it as buffer spans from the mirror. Everything
that Vim derives from insert-mode keystrokes therefore has to be reconstructed
on the nvim side: `.` for a change that went through insert (the companion
recovers the change keys from `vim.on_key` and reads the inserted text off the
buffer, through a bracket it carries across the session's edits), macros (`q` records `cw<Esc>`; the register is rewritten from a
key log after `RecordingLeave`), `vsneo.multi_edit()`, and the held-keys window
behind a pending remote edit. Each of those is a heuristic with a documented
failure mode (text rewritten around the insert, a formatter writing exactly at
the insertion point, a register the log cannot reproduce byte for byte).

The one case that already routes insert-mode typing through nvim is the
shadow of a pending remote edit (`BufferMirror.HasUnappliedRemoteEdits`):
typed characters go through `nvim_input`, nvim inserts them, and the text
comes back as an ordered remote edit. That path works and is exercised on
every `cw`. It is the seed of this experiment.

**The change.** Route *all* insert-mode typing through `nvim_input`, per
buffer or per session, as an opt-in mode. nvim becomes the single writer in
insert mode; Visual Studio receives the text as remote edits, the same way it
receives an `x` or a `dd` today.

**What it buys.**

- `.`, macros and multi-edit become native. The reconstruction code in
  `vsneo.lua` (dot-repeat capture, the macro register rewrite) and the
  routing-behind-remote-edits special case can go, along with their failure
  modes.
- One writer per buffer in every mode. The echo detection in
  `ApplyRemoteLines` shrinks to the tick and in-flight accounting, since
  Visual Studio no longer originates edits while typing.
- nvim's insert-mode features work as in Vim: `<C-r>{reg}`, `<C-a>`, `<C-t>`
  / `<C-d>`, `<C-x>` completion of nvim's own, abbreviations, insert-mode
  mappings with printable lhs (`imap jk <Esc>` - impossible today because typed
  text reaches Visual Studio, never nvim), `'textwidth'`, `'formatoptions'`.

**What it costs.**

- **IntelliSense does not trigger on buffer changes.** Visual Studio's
  completion, signature help and brace completion fire on the typed-character
  *command* (`VSStd2K.TYPECHAR`) going through the view's command chain, not
  on `ITextBuffer.Changed`. Text arriving as a remote edit pops nothing. To
  keep them, the extension would have to synthesize the equivalent after each
  echo lands: send the character to the view's `IOleCommandTarget` as a
  TYPECHAR *instead of* inserting it, with the buffer already holding it (so
  the command must not insert again), or drive `IAsyncCompletionBroker`
  directly with a trigger. Neither is a known-good path; this is the part to
  prototype first.
- **Latency.** A typed character travels VS -> pipe -> nvim -> pipe -> VS
  before it appears. The key->caret figures in the log (p50 about 1.4 ms, p95
  under 5 ms) say the round trip is not the problem; the UI-thread queue is,
  which is why remote edits post at `UiPriority.KeyResponse`. Fast typing
  would ride the same path as `cw` typing does today. Measure with
  `key->caret` and `slow ui` lines before judging.
- **Everything Visual Studio does on typing.** Auto-indent on Enter (a routed
  Enter takes nvim's indenting today, documented), automatic brace and quote
  closing, snippet expansion on Tab, XML doc comment continuation, format-on-
  type (`}` and `;` in C#). Each is either lost, or re-triggered by the
  synthesized command above, or reimplemented on the nvim side (`'indentexpr'`
  is not Roslyn's formatter).
- **Undo granularity.** Remote edits are grouped into undo transactions by
  the mirror; a whole insert session would arrive as many small edits and
  needs to coalesce into one transaction per insert, matching what Vim's `u`
  undoes.

**How to find out cheaply.**

1. Prototype the trigger question alone, without changing routing: with a
   buffer edited by a remote edit (type `cw` then a word, which already
   routes through nvim), try to make completion appear by sending a TYPECHAR
   for the last character through `VsNeoCommandFilter`'s next target with the
   text already in the buffer. If that either double-inserts or does not
   trigger, try `IAsyncCompletionBroker.TriggerCompletion` with a typed-char
   trigger. This decides whether the experiment is viable at all.
2. Add `vim.g.vsneo_insert_via_nvim` (default off). In
   `VsNeoKeyProcessor`, when set, route insert-mode `TextInput` through
   `session.Input` the way the remote-edit shadow already does, and route
   Enter, Backspace, Tab and Delete through `TryRouteBehindRemoteEdits`
   unconditionally. Keep the IntelliSense gate: while a list is open, keys
   still go to Visual Studio.
3. Turn off the reconstruction paths under the flag (dot-repeat capture,
   macro rewrite) and check `.` and `qa...q` natively.
4. Measure typing feel with the log's percentiles on a large file, and count
   `slow ui` lines during a minute of fast typing.
5. Decide per feature what to do about auto-indent, brace completion and
   snippets. A plausible end state: the flag is per filetype, on for plain
   text and configuration files, off for C# where Roslyn's typing services
   matter most.

If step 1 fails, the experiment is dead and this entry should say so.

## `.` from CmdAtom (nvim 0.13)

nvim 0.13 fires `CmdAtom` after each atomic user action - a motion, an
operator, an insert session - with the action's keys and its parts
(`count`, `operator`, `cmd`, `reg`) in the event data. `.` reconstruction
recovered the same keys itself, from a `vim.on_key` log cut at the `n:no`
transition. Spiked on `feat/multi-caret`, live on 0.13 behind
`vim.g.vsneo_cmdatom` (on by default); 0.12 keeps the key log.

What the probes found, against a 0.13 nightly driven over `nvim_input` as
the extension drives it:

- The atom's `text` (the insert's payload) is nil when the text came from
  the mirror's API writes, and so is native `.`'s: it still deletes and
  inserts nothing, and a recorded macro still holds `cw<Esc>`. The insert
  bracket stays; only the key recovery moved.
- `count..operator..cmd` rebuilds the command that entered insert in every
  case tried: counts merge (`2c3w` is `6cw`), shorthands resolve (`s` is
  `cl`, `C` is `c$`), the register is its own field. `keys` itself runs to
  the session's end, so it is only used as a check. An `<C-o>` excursion
  splits the atom (`cw<Esc>`, then `zz`).
- `cgn` arrives as type `operator`, not `insert`; visual changes as
  `visual` (they stay native, as before).
- The atom is deferred: it runs after the insert leave, and when `<Esc>`
  and `.` arrive in one burst, after `.` has started. `.` waits up to 50 ms
  on the event loop for it (`vim.wait`, which consumes no typeahead).
- Several changes can be waiting at once (a macro, a burst), so they queue
  and pair with session atoms in order. A macro or mapping is one composite
  atom with a subatom per session; the tree is flattened. A session atom is
  `insert`, or `operator` with `c` - `dw` is an operator atom too.
- Sessions with no atom (`:normal Afoo`, a script's `feedkeys`) would take
  the next session's atom and shift every pairing after it. Refused by a
  sweep scheduled from `SafeState`: `SafeState` itself runs *before* the
  deferred atoms, so the sweep runs a tick later and only covers changes
  already waiting at `SafeState`.
- `<C-o>` and the command line (`<C-r>=`, which the macro rewrite uses) are
  excursions inside one session, not a leave and a new entry; counted as
  two, one atom had two changes waiting for it.
- `feedkeys` from a script produces no atoms, `t` flag or not, so the
  in-process suites (`dot_repeat`, `multi_edit`) pin the key log;
  `dot_capture` and `cmdatom_dot` drive a child and run the atom path.
- `gi` resolves to `1i`: `.` after `gi` inserts at the cursor, not at the
  last insert position. The key log kept `gi`.

What it bought: the key log's heuristics (a count before the operator, `0`
as a motion, `ddcw` resolving to `cw`) are nvim's own answers now. What it
did not: no code was deleted - the key log stays for 0.12 until 0.13 is the
floor. Worth revisiting then, along with the macro rewrite: 0.13's
`vim.on_key` no longer sees keys read by `getchar()`, so the rewrite's
byte-for-byte check fails (safely) for a macro through a jump label, and
the atoms' `lhs` includes exactly those keys.

## Visual Studio as the only viewport owner

**Today.** Both sides move the view. Visual Studio sends its topline to
nvim (`note_viewport`, after a 40 ms debounce) and nvim sends its own back
in every state push, including the scrolls it makes only to keep its cursor
in its window. Keeping the two from fighting is most of
`ViewportSynchronizer` and the companion's viewport code: an echo ring,
stale-capture marks, `scroll_silent`/`quiet_top`, a known-topline guard,
past-the-end suspension, follow-scroll recognition, edge-jump guards. Every
scroll fix so far (#79, #146, #155, #161) closed one race between them, and
issue 159 (the view jumping back during a wheel scroll) was still open
after 1.9.1.

**The change.** `vim.g.vsneo_viewport_owner = 'vs'` (opt-in, see
`docs/options.md`): vscode-neovim's split. nvim's window follows Visual
Studio one way. nvim reports a topline only right after a scroll command
(the companion flags them per key from `vim.on_key`, so counts and user
mappings count), and the extension applies that report with none of the
guards (`ScrollToNvimTop`). Every other caret move is revealed by Visual
Studio (`ViewportSynchronizer.RevealCaret`): the `'scrolloff'` edge step
`j` already uses, or centring past half a screen. vscode-neovim goes one
step further and runs `<C-d>`/`zz`/`H`/`M`/`L` as editor commands; here nvim
still runs them, so counts, `'scroll'` and the cursor's landing stay Vim's,
and only the resulting topline travels.

**What to find out.** Whether issue 159's reporter (and the maintainer's
own use) sees the jitter go away; whether `H`/`M`/`L` or a scroll command
typed within 40 ms of an edge scroll ever acts on a stale window (nvim's
window catches up through the debounced capture); how far jumps feel
centred by Visual Studio rather than placed by nvim. If it holds up, make
it the default and delete the two-owner guards - the payoff is the code,
not the flag.

**Neovim's side, `'followcursor'`.** The key list is a guess at which
toplines are real scrolls. A Neovim patch (December 2026, proposed
upstream) removes the guess: the window option `'followcursor'`, on by
default; with `'nofollowcursor'` moving the cursor never scrolls the window,
only scroll commands, the mouse, a resize and `winrestview()` do, and the
cursor may sit outside the window. The companion detects the option
(`viewport.native`) and, while Visual Studio owns the viewport, turns it off,
reports every topline Visual Studio did not set itself (`vs_top`), and lets
`note_viewport` place the window and the cursor exactly instead of
clamping the cursor or answering `'away'`. Without the option the key list
stays the fallback. Upstream already lets a `'cursorbind'` cursor sit off
screen, which is the precedent the patch leans on.

## Considered and rejected

Kept here so the reasoning is not lost.

- **`u` after a `<leader>` prefix (`<leader>uS`) reaching nvim.** The
  key processor takes every normal-mode `u`/`<C-r>` as Visual Studio's undo
  (`VsNeoKeyProcessor`, undo ownership in CLAUDE.md), so a mapping whose lhs
  continues with `u` - LazyVim's whole `<leader>u` toggle group - ran an
  undo, dropped the pending `<Space>` with `<Esc>` and sent the rest alone
  (`<leader>uS` became an undo plus `S`, clearing the line). Tried in #149
  (closed): forward `u` to nvim when the which-key prefix plus `u` is a
  mapping or its start. It is a dead end as long as nvim's own undo exists,
  because a forwarded `u` is only safe while nvim really completes the
  mapping, and nothing on the key path can guarantee that:
  - A sequence that does not complete - `timeoutlen` running out (LazyVim
    sets 300 ms, counting on the which-key plugin to hold the prefix, which
    it cannot here), `<Esc>`, a key that matches nothing - makes Vim run the
    held keys one by one, its own `u` among them. nvim's undo tree reaches
    back to the mirror's empty prime: it wiped a whole file in an F5 session.
  - Mapping nvim's `u`/`<C-r>` to Visual Studio's undo (a guard) is not
    enough: a config or plugin mapping `u` itself replaces the guard, the
    guard's `vsneo.cmd('Edit.Undo')` bypasses `UndoRedo` (no insert-session
    grouping, no flash, no caret sync), and it lands in whichever view has
    focus when nvim's `timeoutlen` finally resolves - not the document the
    keys were typed in. Through DTE, `Edit.Undo` also reported "not
    available"; the view's command chain (`EditorRouted`) runs it.
  - "Is a prefix pending?" has no reliable local answer: the showcmd cache
    lags the key, is empty with `noshowcmd`/`showcmdloc`, and stays empty
    for keys read by `getcharstr()` (VSNeo's own f/t, jump labels); the
    which-key prefix goes stale on `<Esc>`, timeouts and keys the command
    filter sends.
  - Forwarding counted or prefixed `u` (`3u`, `"au`, `ru`) also records it
    into macros, where the replayed undo (an async notification) lands
    after the macro's later edits.
  What works instead: no `u` after `<leader>` in VSNeo mappings (the user
  config moved its scroll toggle to `<leader>ts`). A real fix would need the
  decision made in nvim, not on the key path - for example a companion-side
  check that runs the mapping when it completes and otherwise asks the
  extension for its `UndoRedo`, for the document the keys were typed in.
- **Keep `~/.vsneorc` + `~/.vsneo/pack` as the only config.** Small support
  surface, and a ceiling: no plugin manager, no `lua/` modules, nothing
  shared with a terminal config, a VSNeo-only layout to learn. Replaced by a
  real config directory; the rc pair stays as the fallback when that
  directory has no init file, never read alongside it.
- **Let nvim source the user's init at startup (`-u init.lua`, or no `-u`).**
  The canonical moment for plugin managers, but it runs before the
  companion: `vsneo.cmd` and `:Sethandler` do not exist yet, the companion's
  defaults then overwrite the user's mappings, and users need a second file
  to win them back - two layered configs. The companion sources the init
  file instead, where it sourced the rc. Verified against nvim 0.12 with
  lazy.nvim set up that late: start plugins, `VeryLazy`, `keys` and
  `InsertEnter` specs all load. What is lost: `VimEnter`-triggered config,
  and managers that depend on startup-time plugin loading (vim-plug, packer).
- **Default to the user's terminal config.** vscode-neovim's choice, and
  its largest support category. A fresh install must not be broken by
  someone's LSP setup; the default directory is VSNeo's own and the terminal
  config is one setting away.

- **Render nvim's grid inside Visual Studio** (a `ui_attach` renderer in a
  tool window or editor pane). Full fidelity, no sync, and no Roslyn in the
  text: no IntelliSense, refactorings, CodeLens, debugger data tips. It makes
  Visual Studio a window manager for nvim.
- **Reparent Neovide's window.** Same trade as above with a better renderer.
- **Reimplement Vim in C#** (VsVim's way). No process, no mirror, and
  fidelity stalls at what the author had time for; configs, plugins and the
  command line never work.
- **nvim as the host, Visual Studio following.** Type in a real nvim, Visual
  Studio reloads the file on save and provides IDE features through commands.
  Perfect Vim, IDE features only at checkpoints, and Roslyn's own edits
  round-trip through disk.
- **nvim plus the Roslyn language server, no Visual Studio.** Not an
  alternative to VSNeo but the reason it exists: whoever needs the debugger,
  designers, profilers, Live Share or the test explorer cannot leave.
- **Ask nvim per keystroke instead of caching the mode.** Always correct, and
  a round trip per key. The local decision is where the ~1 ms key->caret
  comes from.
- **One nvim window per document.** Simpler switching; but jumplist and the
  alternate file are per window in Vim and users expect them to span files
  (see `TextViewCreationListener.Attach`).
