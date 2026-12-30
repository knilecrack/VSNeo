# VSNeo — working context

Visual Studio keeps its editor. Neovim is the brain behind it.

Neovim owns Vim semantics (mode, motions, operators, registers, marks, macros,
command line). Visual Studio owns rendering, IntelliSense, refactorings, and
undo. They are kept in sync through a mirrored buffer.

This is deliberately **not** the "render nvim in a window" approach. We consume
`nvim_ui_attach` as a *state feed* and let VS keep drawing the text, so Roslyn
features survive. Do not propose embedding a grid renderer or reparenting
Neovide — both were considered and rejected. The alternatives that were
weighed, and the one open design question (routing insert-mode typing through
nvim instead of passing it to VS), are written up in `docs/experiments.md`;
add to it rather than re-deriving them.

## The invariant everything follows from

**The key handler decides swallow-vs-passthrough from a locally cached mode,
with zero I/O. The effect of the key travels over RPC and lands a few
milliseconds later.** Decision local and synchronous; effect remote and async.

Non-negotiable corollaries:

- `TextViewCreated` does bookkeeping only. Eager work there froze VS once
  already. No service resolution, no process start, no RPC.
- No `JoinableTaskFactory.Run`, no `.Result`, no `.Wait()` in the startup path
  or the key path. `RunAsync` only.
- Fallback is a session-level circuit breaker, never a per-keystroke retry.
  Half-swallowed input leaves the buffers drifting and is worse than being off.
- Insert mode passes through to VS untouched so IntelliSense, snippets, and
  brace completion keep working. The only keys claimed in insert are `<Esc>`,
  `<C-w>` (delete word backward, performed VS-side), and `<C-o>`
  (i_CTRL-O: nvim runs one normal-mode command and returns to insert; the key
  processor arms a pending flag keyed off the hub's mode-transition count so
  the command key is routed to nvim even before the niI mode push lands).
  `<C-n>`/`<C-p>` are claimed too but stay Visual Studio-side: Down/Up in an
  open completion list, `COMPLETEWORD` with none, sent through the view's
  whole filter chain as the arrow key would arrive, with our own filter
  stepping aside for it (`VsNeoCommandFilter.ExecAsKey`) - a completion UI
  whose filter sits ahead of ours owns the list's keys. `KeyBindingCleaner`
  frees both chords from File.NewFile/File.Print. With a popup open the list
  walk wins over a user's imap of either key (imaps never run then).
  One exception: while the mirror holds unapplied remote edits, typed
  characters go through nvim instead (see the design notes). A second: while
  nvim's own cursors (0.13) are about to become carets, typed characters are
  held (`CursorSynchronizer.TryHoldTyping`, at most 250 ms) and written at
  every caret once placed, as a raw buffer edit - so a held `(` gets no
  auto-closed `)` and no completion trigger. Space, Enter and Backspace join
  the held text (Enter as a plain line break, no smart indent); any other
  named key or command flushes it first, so nothing typed after runs ahead.
  Text typed after a Visual Studio gesture, before nvim reaches insert, is
  held the same way and typed at every caret once the session is live
  (dropped if it never is), instead of going to nvim as normal-mode keys.
  Replace mode (`R`, `gR`) is not insert: every key - text, `<BS>`, `<CR>`,
  `<Del>`, `<Tab>`, arrows - goes to nvim, which owns the cursor there as in
  visual mode (no caret echo back). Visual Studio's overwrite has none of
  Vim's rules: `<BS>` restoring the original, `gR` replacing screen cells.
  User insert mappings on a single named key (`imap <Left> <Esc>`) are
  claimed too, opt-in: the companion pushes them as `vsneo_imaps` (nvim's
  own defaults filtered out), and both interception points feed the key
  back to nvim, which runs the mapping itself. Not while an IntelliSense
  list is open. `:Sethandler <key> i:vim` can explicitly claim another named
  key and overrides that popup gate; `i:ide` releases one. Printable lhs
  (`imap jk <Esc>`) cannot work: typed text reaches Visual Studio, never
  nvim, as keys. Routing rules are copy-on-write snapshots in
  `Nvim/KeyRoutingRules.cs`, read locally on both key paths.

## Constraints

- VSIX, .NET Framework 4.8. This is fixed: in-process extensions share
  `devenv.exe`, which is Framework-based. Running out-of-process is not an
  option — the new VisualStudio.Extensibility model has no keyboard
  interception surface, and it would add a second RPC hop per keystroke.
- In-proc VisualStudio.Extensibility *can* be added alongside the MEF parts for
  commands/settings/tool windows. It is additive, planned for milestone 3, and
  changes nothing about the key path.
- Target VS 2022 (17.x) and VS 2026 (18.x).

## Layout

SDK-style VSIX project, net472. The earlier hand-written `src/VSNeo/VSNeo.csproj`
is gone: it lacked the project-type GUIDs, so F5 refused to launch it.

A folder under `Editor/` groups a subsystem, not a file type: `Keys/` (the two
interception points and the pure decision tables they read), `Cursor/` (the caret
and its trail), `Effects/` (cursor effects, with its own base types and hence its
own namespace). `Keys/` and `Cursor/` keep the `VSNeo_Extension.Editor` namespace:
the folder is for navigation, and a sub-namespace would only add a `using` to
every consumer.

    VSNeo_Extension/
      VSNeo_ExtensionPackage.cs  AsyncPackage, background load, owns nvim lifetime; Session.cs starts and
                                 restarts it, Settings.cs the enable switch plus key bindings, Commands.cs
                                 VS command execution and the picker catalog, Editor.cs the actions nvim asks
                                 for (selections, ranges, focus, tabs)
      Nvim/MsgPack.Reader.cs     hand-rolled msgpack: the value layer, with the encoder in Writer.cs,
                                 the frame parser in StreamReader.cs, and NvimHandle.cs
      Nvim/NvimRpcClient.cs      msgpack-rpc over a named pipe ([0,id,method,params]); Connect.cs starts
                                 nvim, Send.cs owns the frames and the write lock, Receive.cs the read
                                 loop and dispatch, Answer.cs nvim's own requests
      Nvim/NvimSession.cs        attach/activate split, nvim_input, ui_attach, Lua companion; Start.cs is
                                 the handshake and version gate, Notifications.cs the message switchboard,
                                 Input.cs the key path and its replay hold
      Nvim/NvimProtocol.cs       the rpcnotify/rpcrequest contract version (checked after load)
      Nvim/NvimVersionSupport.cs  refused / warned about / tested nvim versions, pure, unit-tested; in step with build.yml
      Nvim/NvimLaunch.cs         nvim's arguments and config directory (NVIM_APPNAME/XDG_CONFIG_HOME), pure, unit-tested
      Nvim/KeymapCatalog.cs      pushed mapping tables + which-key prefix matching, pure, unit-tested
      Nvim/PromptState.cs        ext_cmdline/ext_messages/ext_popupmenu state + the pager, unit-tested
      Nvim/SearchState.cs        hlsearch matches, count, colors and yank segments, unit-tested
      Nvim/MarksState.cs         per-file marks for the scrollbar, unit-tested
      Nvim/NvimLua.cs            loads Lua/vsneo.lua from beside the assembly
      Nvim/SpanEncoder.cs        VS -> nvim: a snapshot span as set_text lines (CRLF/CR/LF aware)
      Lua/vsneo.lua              the companion (generated from Lua/vsneo/*.lua): state over rpcnotify,
                                 options, VS command mappings
      Nvim/NvimStateHub.cs       companion rpcnotify -> cached mode + cursor; redraw -> cmdline + messages;
                                 Redraw.cs dispatches the stream, Folds.cs folds and number settings,
                                 Keymaps.cs keymaps/recording, Effects.cs cursor effects, Overlay.cs
                                 jump labels, StatusLine.cs the vsneo_statusline snapshot, and
                                 NvimStateTypes.cs holds the payload structs
      Editor/Keys/VsNeoKeyProcessorProvider.cs   the synchronous decision point (WPF keys); Keys.cs handles named
                                            keys and the Ctrl-O windows, Text.cs typed text plus VS-side
                                            undo/redo, Peek.cs which-key and the register/mark peeks
      Editor/Keys/VsNeoCommandFilter.cs          IOleCommandTarget, for keys VS took first; Insert.cs / CmdLine.cs /
                                            Escape.cs carry the claim paths
      Editor/Keys/CommandKeyTable.cs             VS command -> Vim key tables, pure, unit-tested
      Editor/Keys/CtrlODecision.cs              replace-Escape / i_CTRL-O pending windows, pure, unit-tested
      Editor/Keys/InsertKeyDecision.cs          insert-mode claim/routing predicates, pure, unit-tested
      Editor/Keys/PasteDecision.cs              the Paste command's two gestures, pure, unit-tested
      Editor/Keys/IntelliSenseGate.cs            is VS's own UI owed this keystroke?
      Editor/Keys/CaretCommands.cs              VS's add-a-caret commands, resolved by name, matched in Exec
      Editor/Cursor/WholeWordMatches.cs         whole-word matching for those commands, pure, unit-tested
      Editor/Keys/KeyEncoder.cs       WPF keys -> nvim notation
      Editor/BufferMirror.cs     VS -> nvim: one nvim buffer per document, edits as spans; Registry.cs keeps
                                 the one-writer rule and buffer creation, Verify.cs the drift repair,
                                 Receive.cs the remote edits and their drain, Apply.cs one edit in a VS
                                 undo transaction, Send.cs the spans out and the prime
      Editor/Cursor/CursorSynchronizer.cs          both directions, off the key path; Selection.cs draws nvim's
                                            visual selection and hands VS selections back to nvim,
                                            Shape.cs the caret shape and brace-match suppression,
                                            Apply.cs nvim's report onto the caret, Push.cs the caret back,
                                            MultiCaret.cs the multi-caret insert sessions
      Editor/ViewportSynchronizer.cs        grid size + topline, for <C-d>/H/M/L/zz; Capture.cs sends the
                                            view state, Scroll.cs applies nvim's reports, Follow.cs decides
                                            follow-scrolls and edge jumps, Folds.cs the collapsed-row arithmetic
      Editor/TextViewCreationListener.cs    bookkeeping only, see invariant
      Editor/CmdLineOverlayWindow.cs        draws ext_cmdline + wildmenu: a floating, non-activating
                                            window, noice.nvim-style (kind chip, per-kind accent);
                                            Input.cs draws the line, Completions.cs the popup,
                                            Theme.cs the colors, Classify.cs the accent, Native.cs
                                            the window styles and placement
      Editor/RelativeLineNumberMargin.cs    relative line numbers, Vim-style; Render.cs draws,
                                            Glyphs.cs caches shaped numbers, Native.cs hides the
                                            margin VS owns
      Editor/Cursor/CursorTrailAdornment.cs        Neovide-style cursor trail, VS caret untouched; Frames.cs
                                            subscribes the render frames, Motion.cs runs the springs,
                                            Draw.cs the quad
      Editor/Effects/                       cursor effects: ICursorEffect + CursorEffect/ParticleEffect/
                                            HighlightEffect bases, CursorEffectRegistry (names users
                                            enable), CursorEffectHost (draws all, isolates throws),
                                            NeovideEffects.cs, CyberpunkEffects.cs
      Editor/Cursor/CustomCursorAdornment.cs       opt-in own cursor: shapes per mode, VS Code blink styles;
                                            unstyled, still the normal-mode block at end of line /
                                            on empty lines, where VS's overwrite caret is a bar;
                                            Draw.cs places it, Blink.cs animates it, Settings.cs caches
                                            the parsed guicursor strings (CursorStyleDecision.cs, tested)
      Editor/SmoothScroller.cs              Neovide scroll animation for nvim-driven scrolls and the wheel;
                                            SmoothWheelProcessor.cs hands it the wheel notches
      Editor/JumpBeacon.cs                  beacon.nvim-style flash after big jumps and on focus
      Editor/ModeLineTint.cs                modes.nvim-style mode-colored cursor line
      Editor/RemoteLineEdit.cs              nvim line event -> VS span + text, the line-break rules (unit-tested)
      Editor/CmdLinePopup.cs                the cmdline's content control, hosted by CmdLineOverlayWindow
      Editor/StatusLineMargin.cs            'laststatus=2': nvim's evaluated 'statusline' under each view,
                                            fixed height so it never resizes the view per key
      Editor/MessagePager.cs                Vim's more prompt for long output (:map, :messages); Floating.cs
                                            draws messages over a view in a floating window, where the
                                            status bar may be on another monitor
      Editor/ModeStatusBarItem.cs           mode badge, showcmd and messages in the shell status bar; Discovery.cs finds
                                            the bar, Render.cs draws the badge
      Editor/SearchHighlightAdornment.cs    hlsearch rectangles + the [n/N] chip; Draw.cs the
                                            layout pass, Count.cs the chip
      Editor/UndoFlashAdornment.cs          highlight-undo.nvim style flash of what u / <C-r> changed
      Editor/YankFlashAdornment.cs          highlight-on-yank flash, focused view only
      Editor/VisualBlockCaretAdornment.cs   the cursor block in visual mode
      Editor/OverlayLabelsAdornment.cs      jump labels (opt-in s, f/t) and the flash-style backdrop behind them
      Editor/WhichKeyPopup.cs               which-key style pending-prefix popup
      Editor/PeekPopup.cs                   register (") and mark peek popup
      Editor/SolutionExplorerVim.cs         opt-in Vim navigation in Solution Explorer: an InputManager filter
      Editor/SolutionExplorerVimKeys.cs     its pure key -> action table (j/k, gg/G, h/l, o/Enter, q; unit-tested)
      Editor/SyntaxTargets.cs               Roslyn text objects and motions (af/if/ac/ic, ]m [m ]M [M ]] [[), pure, unit-tested
      Editor/SyntaxRequests.cs              answers nvim's vsneo_syntax rpcrequest: Roslyn document -> SyntaxTargets,
                                            else the code model (C++) -> CodeModelTargets, else "no_tree"
      Editor/InfoRequest.cs                 the diagnostics report: :VSNeoInfo and Tools > VSNeo: Diagnostics
      Editor/CodeModelTargets.cs            the same targets over EnvDTE FileCodeModel elements, pure, unit-tested
      Infrastructure/CircuitBreaker.cs
      Infrastructure/ProcessJob.cs          KILL_ON_JOB_CLOSE, so nvim cannot orphan
      Infrastructure/ColumnMapper.cs        byte <-> char, single source of truth
      Infrastructure/FoldRows.cs            screen rows over collapsed regions, for viewport math
      Infrastructure/RenderTier.cs          software-rendering detection; costly effects stand down
      Infrastructure/Log.cs                 lifecycle diagnostics -> %TEMP%\vsneo.log
      Infrastructure/Perf.cs                key->caret percentiles, slow-ui and ui-stall lines
      Infrastructure/LatencyStats.cs        the percentile ring Perf reports from
      Infrastructure/UiPriority.cs          KeyResponse (Send) vs Decoration (Input) dispatcher priorities
      Infrastructure/KeyBindingCleaner.cs   unbinds the chord prefixes Vim needs (Ctrl+E, Ctrl+W, ...)
      Infrastructure/Fanout.cs              per-subscriber isolated event delivery for the buffer events
      Infrastructure/VSNeoOptionsPage.cs    Tools > Options > VSNeo
      Seeky/SeekyCommands.cs                the Tools.Seeky* chord commands (vsct), the jump record
      Seeky/VsNeoSeekyHost.cs               ISeekyHost: the bridge from VSNeo.Seeky to nvim, the job object, DTE

**Two interception points, by necessity.** The KeyProcessor sees WPF key events;
anything Visual Studio has already turned into a command never reaches it.
`Escape` is the case that proves it - VS routes it as VSStd2K `CANCEL` through
`IOleCommandTarget`, so `PreviewKeyDown` is never called for it. `Ctrl+[` is the
same story. Characters and chords go through the KeyProcessor, commands through
`VsNeoCommandFilter`. The arrows, Home/End, PageUp/PageDown, Delete and
Backspace are commands too (`VSStd2K.RIGHT`, never a `PreviewKeyDown`), so in
normal, visual and operator-pending mode `TryHandleNormalModeKey` sends them to
nvim as keys. Left to Visual Studio they moved its caret, which reached nvim as
a position rather than a motion: `c3<Right>` had nothing to consume, `<Right>`
wrapped lines, and in visual mode the caret started from the selection's
exclusive end. For the same reason `CursorSynchronizer` never echoes Visual
Studio caret moves back to nvim while in visual mode: the caret sits one past
nvim's cursor there by design. Nor in operator-pending mode: Vim fixes the
operator's start when the operator key arrives, so a cursor set while the
motion is owed moves only the end, and the motion runs over a range nobody
typed (`c<Right>k` deleted two lines when the `<Right>` went to Visual Studio).

The filter's place in the view's chain is not guaranteed: every filter added
after it runs first, and one that takes CANCEL to close its own completion list
kept Escape from ever reaching nvim (still in insert, the next `G` typed into
the file). `Editor/Keys/KeyPriorityTarget.cs` is a shell priority command target
that sees CANCEL before the whole chain and hands the insert-mode Escape to the
focused view's filter (`TryClaimInsertEscape`); the same keystroke then passes
through `Exec` untouched. The navigation keys take the same door
(`TryClaimNavigationKey`): a filter ahead of ours that handled RIGHT without
forwarding it left `c<Right>`'s `c` pending, and the next letter completed it
as `ch`, `cl`, `ck`, `cc`. The priority claim declines while the pager or the
command-line overlay owns the keys, and in insert mode, so those keep their
place in `Exec`'s order. Two more guards on the mode cache: the companion
pushes state after every `<Esc>` it receives (`vim.on_key`), so a cache that
drifted to Insert heals on the next Escape instead of never - no ModeChanged
fires when nvim has nothing to leave; and `IntelliSenseGate` dismisses any
async-broker completion session (`IAsyncCompletionBroker`, which is what
Roslyn uses; legacy `ICompletionBroker` sessions are not hooked) triggered in
normal, visual or operator-pending mode.
`vim.g.vsneo_esc_closes_popup` opts out of the one-press rule: with a popup
open in insert, `TryHandleEscape` declines the key, Visual Studio closes the
popup, and insert mode stays.

## Visual Studio commands from Vim mappings

The reason for keeping VS as the editor, and the thing neither tool gives you
alone. `vsneo.cmd(name)` runs any command by the name in
Tools > Options > Keyboard; `vsneo.goto_cmd(name)` does the same after recording
the jump in nvim, so `''` comes back from it.

    vim.keymap.set('n', '<leader>b', function() vsneo.cmd('Build.BuildSolution') end)

Defaults wire `gd`, `gD`, `gi`, `gr`, `[d`, `]d` to Roslyn's navigation, and `K`,
`<leader>rn`, `<leader>ca`, `<leader>f` to quick info, rename, quick actions and
format. Vim's own `gd` is a same-file text search and is strictly worse here.

Navigation history is Visual Studio's too: `<C-o>`/`<C-i>` map to
`View.NavigateBackward`/`View.NavigateForward`, whose stack records F12, Find
All References, error-list jumps and Ctrl+- - none of which nvim's jumplist
ever sees - and walking it needs no cross-file follow machinery. nvim's
jumplist is still written (motions, `goto_cmd`'s `m'`), so `''` and `g;`/`g,`
stay native. `<C-i>` and `<Tab>` are one key to nvim, so plain Tab in normal
mode walks forward as well - Vim's own default does the same.

Most commands run through `DTE.ExecuteCommand`, but that global route is not
what the language services see from a keystroke: invoked there, the C++
service answers `Edit.GoToDefinition` with a modal "Command requires one
argument" (outside the editor's context it wants the symbol spelled out) and
throws `E_FAIL` in others. Navigation commands are therefore routed through
the active view's `IOleCommandTarget` (`VSStd97CmdID.GotoDefn`) - the chain
F12 itself takes - with DTE as the fallback (see `EditorRouted` in
`VSNeo_ExtensionPackage.Execute`; extend it as more commands turn out to be
editor-route-only).

One class of commands is not reachable by name at all: out-of-proc
VisualStudio.Extensibility contributions (standalone SeekyVS) never surface in
`DTE.Commands` (verified against a running instance). The Seeky picker is
therefore embedded in this extension (the `VSNeo.Seeky/` project,
reached only through `ISeekyHost`): `vsneo.seeky(mode, query)`
sends a `vsneo_seeky` notification and `OnSeekyRequested` shows
`SeekyPickerController` - no second extension. The fff engine itself does
not run in devenv: `SeekyEngine/` builds `seeky-engine.exe` (.NET 10,
self-contained), shipped under `Seeky\Engine\` with `Tools\fff_c.dll`
beside it, and `VSNeo.Seeky/SeekyEngineClient.cs` (with `Transport.cs`) talks to it over a named pipe
(JSON lines; the protocol is at the top of `SeekyEngine/EngineServer.cs`).
A crash or a leak in the native engine ends that process, never Visual
Studio. The engine starts on the first picker show, never at package load,
sits in a kill-on-close job like nvim, and also exits with its parent pid;
a second death in a session opens the circuit and the picker says the
engine stopped. Seeky's own files come straight from the `external/Seeky`
submodule (`vs2026/SeekyVS`), never copies: the engine compiles its fff
client, symbol index and matcher and ships its `fff_c.dll`; `VSNeo.Seeky`
compiles `SeekyState`, `RecentFiles`, `SymbolClassifier`, `SymbolOutline`,
`FuzzyMatcher` and `SeekyRange` for net472 (Seeky fences its .NET 10-only
spellings with `#if NETFRAMEWORK`); and the VSIX ships Seeky's
`WebUI/index.html`. Change any of them in Seeky, never here, then move the
submodule (`git submodule update --remote external/Seeky`; `git diff
--submodule=log` lists the Seeky commits it brings). So both pickers behave
identically and share frecency/history databases under
`<workspace>\.vs\seeky\`.
The embedding goes past upstream where being in-proc allows: Document
Outline (`outline`, the page's `path` mode) classifies the active view's
`ITextSnapshot` - unsaved edits included - and previews that snapshot
rather than the file on disk; and picks land Vim-style, on the first
highlighted match (grep) or the symbol name (symbols, outline), else on
the first non-blank. The page's `open` message carries only path and
line, so the controller remembers each posted row's column
(`jumpColumns`) instead of changing the page contract shared with
upstream. Current File (`lines`, `VSNeo.Seeky/LineSearch.cs`) searches the
same snapshot - smart case, results in `/` order from the caret - and
needs a page change: a `lines` mode that renders like grep without
file headers. Seeky's page is the superset: VSNeo's modes, the `nvim`
theme and prompt normal mode activate only when the host asks for them,
and the keys only VSNeo handles (Ctrl+V/X splits, Ctrl+Q quickfix) only
after `setState` carries `vsneo: true`, so standalone SeekyVS keeps
Ctrl+V as paste. Keep any further page change equally additive, and make
it in Seeky.

Quickfix (Ctrl+Q and its variants) is for search triage and batch work;
Ctrl+B is the separate export of marked rows - or the selected one, never
every listed result - to Visual Studio Bookmarks, for curated, saved
locations. It does not replace quickfix. Visual Studio has no public call
for "bookmark this line of that file": `VSNeo.Seeky/SeekyBookmarks.cs` does
what Visual Studio's own Bookmark All does (`IVsFindTarget.MarkSpan`),
asking the text manager for its private bookmark manager and calling
`CreateItem`. Both interfaces are declared there by IID with only the first
vtable slot each; a Visual Studio that moves them fails the export with a
status line and nothing else. A file that is not open is loaded through an
invisible editor (no tab), on the UI thread, which is why one export is
capped at 25 (`SeekyBookmarkExport.Cap`, with the row selection, pure and
unit-tested); a line that already has a bookmark is skipped. The page's
`bookmarks` message is additive like the rest: sent only under
`vsneo: true`.

`resume` re-shows the hidden window without the `reset`/`setMode`
sequence: the page never clears itself on hide, so query, results and
selection come back as left (falls back to files when nothing was
shown yet or the solution changed).

The default keys are Visual Studio chords, not nvim mappings:
`VSNeo_Extension.vsct` declares `Tools.Seeky*` commands bound to
Ctrl+Shift+Alt+O/I/G/L/,/B/M/R (standalone SeekyVS's letters plus three),
and `Seeky/SeekyCommands.cs` runs them. `KeyEncoder` never sends a
Ctrl+Alt chord to nvim, so this is the only place they can live - and
they work in insert mode and take no key from nvim. A command records the
jump (`m'`) only in normal mode: `:normal!` over RPC flaps insert mode.
Standalone SeekyVS binds the same chords; with both installed, which one
answers is up to Visual Studio - disable the standalone. Visual Studio
resolves any such tie against us, so `KeyBindingCleaner` also takes the
Seeky chords from every command that is not `Tools.Seeky*` (Live Share
ships Ctrl+Shift+Alt+O: pressing it started Live Share, a 6 s stall,
instead of the picker). "The Seeky chords" means whatever the eight
commands are bound to at startup, read fresh each run - the vsct defaults
until the user rebinds. Never a fixed list: a chord the user moved Seeky
off is theirs to give to anything else, and a fixed list took it back at
every startup. It cannot see system-wide hotkeys - another
program's `RegisterHotKey` eats the first press and only autorepeat gets
through - so a chord that works only when held is someone else's.

Focus is handed over explicitly in both directions, because neither
side does it on its own. Hiding the picker reactivates Visual Studio's
main window but restores no WPF focus inside it: the text view kept no
keyboard focus and drew no caret, intermittently. `HidePopup` therefore
refocuses the editor the picker opened over (Escape) or the document a
pick opened (`FocusEditor`, deferred to Input priority so Visual
Studio's own activation handling cannot undo it); a click into another
Visual Studio window closes the picker without stealing focus back.
Alt+Tab to another program closes it too, and that does refocus the
editor: coming back, Visual Studio restores no focus itself. Into the page,
WPF's `webView.Focus()` is a no-op while WPF still believes the control
holds focus (Win32 focus left through the WebView2 child HWND, which
WPF does not track), so `FocusPage` clears first. The page keeps its
own focus on the prompt (row clicks cancel the focus change, window
focus refocuses it) and handles Escape at document level: Escape used
to live on the input's keydown only, so the picker could not be closed
until the input was clicked. The window handles Escape too, for when
focus is on the WPF window rather than inside the page.
The mouse pointer needs the same care: Chromium hides it while typing
into the page and only shows it again on a mouse move over the page.
Its hide is the `ShowCursor` display counter, shared across the input
queues Windows attaches for the cross-process WebView2 child, so hiding
the picker right after typing left no pointer over Visual Studio until
the picker was reopened and moused over. `HidePopup` checks
`GetCursorInfo` after every hide and raises the counter back to zero
(`SeekyPickerWindow.EnsurePointerVisible`, logged when it acts).

Folding is Visual Studio outlining, mirrored into nvim as manual folds
(`Editor/FoldSynchronizer.cs`, plus `Apply.cs` and `UserFolds.cs`, and the fold section of `vsneo.lua`). Region
boundaries always come from Visual Studio - they are the language service's -
and the closed/open state syncs both ways: VS → nvim rides the
`RegionsCollapsed`/`RegionsExpanded` events plus a full push on every document
switch (manual folds are window-local in nvim and do not survive one); nvim →
VS is polled, because nvim has no fold-changed event - the companion diffs
`foldclosed()` against the last agreed state on every state push and reports
the actual closed set, which FoldSynchronizer reconciles into outlining.
Line edits shift every fold on both sides (each tracks its own), but the
companion's agreed boundaries go stale, so its detection is gated on
`changedtick` and FoldSynchronizer resends the full region set 400 ms after
editing pauses - without that pair, an edit above a collapsed region
phantom-reported and expanded the fold. That resync is also why a full
rebuild (`folds_set`, which runs `normal! zE`) must never execute outside
normal mode: it routinely lands while nvim is still in insert (Enter inside a
region shifts the region's end line), and `:normal!` over RPC then flaps the
mode i → n → i with `ModeChanged` firing only on the way out - the last state
push says "n" while nvim is back in insert, and the extension's mode cache
sticks at Normal (wrong badge, block caret via VS overtype, an open nvim → VS
caret gate snapping the caret onto nvim's lagging cursor) until the next
keystroke. The rebuild defers to the return to normal mode (`pending_folds` + a
`ModeChanged` autocmd in `vsneo.lua`).
Either side's answering push compares equal against its agreed copy and
no-ops, so there is no toggle loop. `za`/`zo`/`zc`/`zd`/`zR`/`zM`, the
`zj`/`zk`/`[z`/`]z` motions, counts over folds, and `'foldopen'` auto-opens
(search, `%`, marks) are all native nvim behavior now. `zf` is the one mapped
key: an nvim-only fold would be transient (the next full sync recreates only
VS-known regions), so the range goes to Visual Studio, where
`Editor/UserFoldTagger.cs` turns it into a real outlining region (a custom
`ITagger<IOutliningRegionTag>` over an in-memory, per-buffer store; the tag
type marks user folds), and the `RegionsCollapsed` event round-trips back
into nvim as the manual fold. `zd` splits by origin: a user fold's region is
removed, a language fold only expands and stays collapsible. User folds are
session-scoped - VS recreating the ITextBuffer for a reopened document drops
them, matching nvim's manual-fold lifetime. The `:fold` ex-command stays
native and nvim-only (transient). nvim folds are line-granular while VS
extents can start mid-header-line; the fold spans `[extent start line, extent
end line]`, which keeps cursor and motion semantics aligned (the fold start
is the header line in both). As a safety net for sync gaps, a motion that
still lands strictly inside a collapsed region is snapped Vim-style
(`CursorSynchronizer.SnapOutOfCollapsedRegion`): just past the region when
moving down, onto the fold's header line when moving up, and the snapped
position is pushed back to nvim.

Window management is mapped the same way. `:split`/`:vsplit` and the `Ctrl-w`
family call `Window.Split`, `Window.NewVerticalTabGroup`,
`Window.NextSplitPane` and friends. `Ctrl-w h/j/k/l` are directional for real:
Visual Studio has no directional "go left / go right" command between splits,
so the Lua mapping sends a `vsneo_focus` notification and
`Editor/SplitNavigator.cs` resolves the adjacent tab group from the on-screen
document frames' geometry. The same class owns `<C-6>`: a most-recently-used
walk over the frames it has seen focused (first press is the alternate-file
toggle, repeated presses walk deeper), and `Editor/TabJumper.cs` owns `gb`,
a PeasyMotion-style labeled tab jump driven through tab-caption overrides.
`Ctrl+W` is unbound from `Edit.SelectCurrentWord` by
`KeyBindingCleaner` so it can serve as the window prefix.

`:e` is routed the same way: an `:Edit` user command (uppercase, plus a
position-guarded cmdline abbreviation, like `:Vsc`) runs `File.OpenFile`.
Left to nvim it would load the file into a buffer nvim owns - VS never opens
it, the mirror drops its edits as "some other document", the state pushes keep
reporting positions from a file nobody shows, and a later mirror for the same
path hits E95 naming its buffer. A bare `:e` reopens the current document in
VS; a directory argument (`:e .`) is an explorer request and routes to the
Solution Explorer instead. netrw itself cannot work here - its directory
buffers are foreign buffers VS can never show - so its `:Explore` family is
force-overridden (the plugin loads before the companion, so preventing the
load is not an option): every variant runs
`SolutionExplorer.SyncWithActiveDocument` + `View.SolutionExplorer`, VS's
equivalent of "explore from here". Optional tree navigation lives in
`Editor/SolutionExplorerVim.cs`, off by default in Tools Options. A WPF
`InputManager` filter acts only while Solution Explorer is the active window
and no text input has focus; `UIHierarchy` performs movement/default actions
and `IVsUIHierarchyWindow.ExpandItem` handles `h`/`l`. `UIHierarchy` knows only
the solution's tree - in Folder view it reports no selection - so any action it
cannot take falls back to raising the arrow/Home/End/Enter key on the focused
tree element. Solution Explorer is resolved on the first key, never at attach:
it is created lazily, and an attach that required it never retried. This is
separate from editor key routing and never feeds these keys to nvim.
The other doors into foreign buffers are intercepted too: `:b`/`:buffer`
resolve against nvim's buffer list and open the target in VS (a `:Buffer`
user command plus abbreviations), `:bn`/`:bp` ride `Window.NextTab`/
`PreviousTab` (VS is the window manager; tab order, not buffer-list order).
`gf` is deliberately not mapped - configs bind it themselves (the sample rc
sends it to `Edit.GoToFile`), and native `gf` lands on a real file through
the follow logic anyway. And any nvim-initiated switch that still
lands on a real file - a global mark, a plugin - is
*followed*, not snapped back: `TextViewCreationListener` runs `File.OpenFile`
on it, and the normal attach path takes over. A file nvim loaded itself is
adopted by the mirror (`vsneo.find_buffer`, or `nvim_buf_set_name` would hit
E95); the prime makes VS's text win, discarding unsaved edits a plugin made in
nvim's copy - VS owns files. Snap-back remains for buffers that cannot be
documents: unnamed, scratch, netrw's directory views, deleted files.

## Milestones

1. **Mode and navigation** — read-only mirror, `nvim_input` for motions, cursor
   applied back, mode in status bar. No operators. *(done)*
2. **Operators** — `nvim_buf_attach` + `on_lines` applied back into VS, grouped
   into `ITextUndoHistory` transactions. *(done)*
3. **`ext_cmdline`** — real `:` and `/`, drawn by `CmdLineOverlayWindow` (with
   `CmdLinePopup`) as a floating window over the text.
   Keys VS claims as commands (Enter above all) are routed in
   `VsNeoCommandFilter.TryHandleCmdLine`, scoped to CmdLine mode. `:%s/a/b/g`
   works end to end. *(done)*
4. **`ext_messages`, search highlights, `hlsearch`.** *(done: ext_messages margin,
   mode text, and hlsearch adornment all implemented)*
5. **Config loading** — one config, either/or: `init.lua` (else `init.vim`) in
   the config directory, else the `~/.vsneorc` pair. The directory is
   `%LOCALAPPDATA%\vsneo` (`NVIM_APPNAME=vsneo`, apart from the terminal
   config), or Options > Config directory / `VSNEO_CONFIG`, which
   `Nvim/NvimLaunch.cs` turns into `XDG_CONFIG_HOME` + `NVIM_APPNAME` - the
   only way nvim takes a location. nvim still starts with `-u NORC`: the
   companion sources the init file at the rc point (`060-syntax.lua`), after
   its defaults and API, before the forced options. Sourcing it at nvim's
   startup instead was rejected (see `docs/experiments.md`). `g:vsneo` is set
   by `--cmd` so `plugin/` files and plugin specs can guard on it. The
   companion's `nvim_exec_lua` has a 120 s timeout because a plugin manager's
   first run installs inside it. Typing keys (`<CR>` `<BS>` `<Tab>` `<S-Tab>`
   `<Del>`, and the completion keys `<C-Space>` `<Up>` `<Down>` `<C-e>`
   `<C-y>` `<C-f>` `<C-b>` `<C-k>`) are claimed in insert only from a global
   mapping the user's own files made, or one present at
   `vsneo.keymaps_refresh()`: autopairs and completion plugins map them, and
   claiming those took Enter and Tab from IntelliSense. Who made a mapping is
   recorded by wrapping `vim.api.nvim_set_keymap` (the first stack frame
   outside `$VIMRUNTIME`): a Lua mapping's `sid` is the script being sourced,
   so a plugin's `setup()` called from init.lua carries init.lua's.
   The config directory is kept off the runtimepath during nvim's startup
   (`NvimLaunch.HideConfigDirectory`) and put back before the init file runs;
   its `ftdetect/` (into `filetypedetect`: startup's detection ran while it was
   hidden, and loads once), `plugin/` and `after/plugin/` are sourced after it (unless a plugin
   manager already did), as Neovim orders them - at startup they ran before
   init.lua's mapleader and before the companion's defaults. After sourcing,
   the companion also restores `packpath` (lazy.nvim resets it), closes floats
   the config opened and returns to the window it was in (lazy.nvim's install
   view), forces `showtabline=0` and `winbar=` (a row each off nvim's window;
   also re-checked, scheduled, after BufWinEnter/WinNew/VeryLazy/LazyLoad,
   since OptionSet does not fire inside another autocmd),
   and stops Treesitter again after the config's own FileType handlers. The
   default app name moves the data directory to `vsneo-data`, so the
   terminal's `nvim-data\site` (Treesitter parsers) is appended to the
   runtimepath. Two things the first real run
   found: lazy.nvim resets the runtimepath at setup, which here lands after
   nvim's startup load rather than before it - matchit's `%` mapping stayed
   and its autoload directory went (`Unknown function:
   matchit#Match_wrapper`), so the companion re-appends whatever the config
   dropped; and the options page is only readable on the UI thread, so
   nvim's start awaits that read (`optionsLoaded` in `InitializeAsync`) -
   resolved before it, the Neovim path and config directory options were
   always the defaults at startup. *(done)*

## Open work and known issues

- Tools > VSNeo: Restart Neovim retries only while nothing is attached. The
  startup failure (a missing or wrong nvim path) is the case it exists for;
  after a live session dies, the document mirrors still hold its `NvimSession`
  and a replacement would leave every mirror writing to a dead client. That
  case asks for a Visual Studio restart. `RestartSessionAsync` checks
  `TextViewCreationListener.AnyMirrorAttached` for exactly this reason.
- `Ctrl+F` is still VS's Find. Deliberate: Vim's replacement is `/`, which is now
  drawn by `CmdLineOverlayWindow`. Add it to `KeyBindingCleaner.Chords` if you
  want Vim's page-forward instead.
- `KeyBindingCleaner` unbinds through DTE, and those writes only reach disk on a
  clean shutdown - a killed instance loses them and the chord is bound again
  next launch. In practice that is harmless: the cleaner re-runs at every
  startup, so the loss self-heals. The bug that actually bit was timing, not
  persistence - the pass used to wait for nvim readiness (`OnReadyChanged`),
  leaving the chord prefixes dead for the first seconds of a session. It now
  runs at package load, in parallel with nvim startup, and verifies the bindings
  it touched in the same enumeration instead of walking every command twice.
  Removing a binding by hand in Tools > Options > Keyboard still persists more
  durably than any of this.
- `ViewportSynchronizer` cannot represent a VS viewport scrolled past the end
  of the file: nvim clamps its topline to `lineCount - height`, so the report
  that comes back matches nothing in the echo ring and applying it yanks the
  view back up. Topline is not pushed there, and nvim's scroll reports are
  ignored until the view is back in range. A caret scrolled off screen is
  handled one of two ways (issue 159). By default nothing moves in nvim:
  `note_viewport` answers `'away'`, the cursor stays on the caret with nvim's
  window around it, the next key acts from the caret, and
  `ViewportSynchronizer.ReturnToNvimWindow` scrolls the view back to nvim's
  topline - the last window the caret was seen in, not the view as it was
  before the scroll - when that key moves the caret or edits at it. A key
  that does neither (`zt` with the caret already on the top row) leaves the
  view away. Visual Studio moving the caret outside nvim's window (a click
  in the scrolled view, a debugger step) makes `set_cursor` scroll nvim's
  window, and over RPC the pushes of that move fire after the call returns:
  they report no topline (`quiet_top`) until Visual Studio places the window
  or a key is typed - reported, nvim's centred window moved the view. With
  `vim.g.vsneo_wheel_moves_cursor` it is Vim's own rule instead - the cursor
  never leaves the screen: `note_viewport` clamps nvim's cursor into the
  window, flagged synthetic so Visual Studio's caret stays put, and
  `H`/`M`/`L`, `zz` and the first motion after a wheel-scroll all compute
  against what is on screen; nvim's cursor rejoins the caret the moment it
  scrolls back into view. That was the only behaviour until users took the
  unseen cursor's next `j` for a random jump. The clamp's own pushes carry no
  topline (`scroll_silent`): moved further than a window, nvim centres on the
  cursor first, and that transitional topline pulled the view back half a
  screen. `visual_select` takes Visual Studio's topline for the same reason -
  in visual mode `note_viewport` defers, and a mouse selection made after a
  wheel scroll reported the window nvim scrolled to reveal its cursor.
  Whether the caret is on
  screen is decided by VS's laid-out lines (a hidden or scrolled-out position
  has none), not by topline + height arithmetic - a collapsed outlining region
  compresses the view, and arithmetic called such a caret "outside the window"
  while it was plainly visible, so the next motion snapped back to the window
  edge.
  A capture waiting out its 40 ms debounce when nvim scrolls describes the
  view nvim just left, and flushing it after the scroll put nvim's window and
  cursor back (`note_viewport` sets both): `gg` then a quick `j` landed one
  line below the pre-`gg` position. Worst under smooth scrolling, where no
  layout is captured until the animation ends. `ApplyScroll` marks pending
  captures stale (`_captureStale`); `Flush` skips them until the scroll's own
  layout captures again.
  Viewport math counts screen rows, never buffer lines (`Infrastructure/FoldRows.cs`
  over the collapsed regions; nvim's mirrored folds make a closed region one row
  on both sides). Three places once used `topline + height` arithmetic and each
  misfired with a fold on screen: the past-the-end check (nvim clamped a topline
  it could not show, and the clamp yanked the view on every wheel tick - the
  flicker near folded file ends), the edge-scroll amplifier (a caret mid-view
  judged at the edge, a "centred" topline off centre - the view jumping a line
  or two), and `note_viewport`'s clamp (nvim's cursor dropped mid-window; it
  now reads `line('w$')`). With `VSNEO_TRACE_KEYS=1` (Debug build) every
  applied nvim scroll logs a `scroll:` line: nvim's topline, the view's, the
  cursor, and whether it was amplified.
  The first log read with those lines found the held-`j` bounce: an amplified
  edge jump's topline reached nvim only through the debounced capture, and
  key repeat outpaces the debounce, so it arrived 200-700 ms late; nvim's own
  window kept scrolling a line per key, and once the edge-jump guard lapsed
  its reports dragged the view back up (the scroll bar dropping and returning).
  `SendAmplifiedTopline` now tells nvim at once via `vsneo.set_topline`, which
  moves only the topline - never the cursor, which leads the lagging caret
  mid-repeat - and refuses one that would put the cursor off screen.
  Opt-in experiment (`vim.g.vsneo_viewport_owner = 'vs'`, see
  `docs/experiments.md`): Visual Studio alone moves the view. nvim reports a
  topline only right after a scroll command (`viewport.cmd`, set per key from
  `vim.on_key`), `ApplyScroll` takes it unguarded (`ScrollToNvimTop`), and
  every other caret move is revealed by `ViewportSynchronizer.RevealCaret`
  (scrolloff edge step, or centred past half a screen). On an nvim with the
  proposed `'followcursor'` option (`viewport.native`) the companion sets
  `'nofollowcursor'` instead: nvim's window never follows its cursor, every
  topline Visual Studio did not set (`vs_top`) is reported, and
  `note_viewport` places window and cursor exactly. The guards described
  here are for the default two-owner mode only.
  Vertical `scrolloff` is user configuration, not a forced zero. The companion
  pushes its effective window-local value; follow-scroll recognition uses that
  offset and VS's laid-out lines check the padding. Half-screen edge
  amplification is opt-in (`vim.g.vsneo_edge_jump`, scrolloff 0 only); by
  default `j` at the edge scrolls one line, as in Vim. nvim's scroll report
  arrives before the caret update of the same push, so `HandleFollowScroll`
  takes the edge step, padding included, in one move; with smooth scrolling
  on it glides (`SmoothScroller.EdgeStep`,
  `vsneo_scroll_edge_animation_length`, 0.1 s), and a held key
  retargets the running glide. The caret apply (`KeepScrollPadding`) covers
  the steps nvim did not scroll for (CodeLens: the view holds fewer lines).
  Plain wheel notches glide on the same spring, in pixels
  (`SmoothWheelProcessor`, `SmoothScroller.Wheel`); nvim is told the estimated
  landing topline at once (`NoteWheelTarget`), so a key pressed mid-glide acts
  on the window the wheel is headed for. `KeepScrollPadding` stands aside
  while the wheel glides: nvim moving its cursor into that window's
  'scrolloff' rows is not an edge step, and taking it for one cancelled the
  glide short of the topline nvim held. A caret that a key moved during the
  glide is brought on screen at the landing (CodeLens: the view can hold
  fewer rows than the window nvim placed it in); one the wheel merely
  scrolled away from stays put.
  Across a document switch nvim's window still shows the document being left
  until `nvim_win_set_buf` returns (`TextViewCreationListener.SwitchingNvimBuffer`):
  caret and viewport pushes wait and nvim's reports are dropped meanwhile -
  applied, they put `gd` into another file at its top and left a `<C-o>`
  target off screen. Jumps made through Visual Studio commands (`CenterAfter`
  in `VSNeo_ExtensionPackage.Commands.cs`: definition, back/forward, errors)
  land centered, as `gdzz` would: `CenterWhenLanded` polls for the caret to
  move and settle, and gives up after two seconds or at the user's next key,
  click or wheel notch. External toplines retain nvim's native
  padding correction: temporarily zeroing and restoring the option does not
  work because restoring it immediately adjusts the window again.
  nvim does not service RPC between the keys of a sequence (`gg`, `dw`, `"a`),
  so a `note_viewport` sent after the first key runs after the last one, with
  view state from before the command: the showcmd margin that once appeared
  on `g` resized the view and flushed, and the old cursor came back after `gg`.
  Every `note_viewport` therefore carries nvim's cursor as the hub last saw
  it; the companion drops the update (returns false) when the cursor has moved
  since, and the extension resends from fresh state. The topline goes along
  too: `zz`/`zt`/`zb` scroll without moving the cursor, and an update queued
  behind the first `z` (then the showcmd margin resized the view) put the old
  topline back right after `zz` - before Visual Studio heard the scroll, or
  after, with the restore dropped as an echo. `zz` intermittently did
  nothing. The companion accepts the topline Visual Studio last heard or
  last set (`vs_top`), and drops anything else once.
- Drift between the two buffers is repaired by comparing them 500ms after
  editing stops (`BufferMirror.Verify`). Now a safety net rather than the
  mechanism, since `on_lines` applies nvim's edits directly. A large drift
  (for example from an external file change or a reload) re-primes nvim from
  Visual Studio instead of stopping the mirror. Only five consecutive failed
  repairs stops it. The delay doubles per consecutive drift, capped at 30s.
  The check is kept cheap on purpose, because it runs on every editing pause:
  `RemoteBufferChanged` carries the buffer id so only the edited document's
  mirror verifies (it used to wake every open mirror); a pass where neither
  the VS snapshot version nor nvim's changedtick moved since the last
  agreement hashes nothing on either side (`vsneo.buffer_hash(buf,
  known_tick)`); and the VS-side hash streams the snapshot through reused
  buffers - the old whole-file string copies landed on the large object heap,
  and only gen2 collections free that.
- Visual Studio's line model also breaks lines on U+0085, U+2028 and U+2029;
  nvim's does not. The prime and the hash both walk VS lines, so nvim holds one
  extra line per such break and the two still hash equal; an nvim edit touching
  that line writes the break back as the file's CRLF. Known, unfixed.
- Typing in the shadow of a pending remote edit is routed around the wipe
  race: a c-family command deletes text as it enters insert, and the
  deletion's lines event travels ahead of the mode push on the wire, so a
  mode cache reading Insert guarantees the edit sits in the mirror's
  incoming queue - not yet applied. A character typed into Visual Studio in
  that window lands in the pre-deletion buffer, the queued deletion wipes
  it, and its echo back (nvim accepted it, clamped) is dropped as
  self-originated: the "typed letter jumps to the start of the line" bug,
  most visible on `cc`/`S`/`cw` in indented blocks. While
  `BufferMirror.HasUnappliedRemoteEdits` (an in-memory queue read, zero
  I/O) the key processor sends insert-mode text through `nvim_input`
  instead; nvim inserts post-deletion and the letter returns through the
  same ordered stream. Enter and Backspace are routed the same way, from
  `VsNeoCommandFilter.TryRouteBehindRemoteEdits`: VS turns them into
  commands before the key processor sees them, and left to VS they would
  edit the pre-deletion buffer between routed letters. Every routed letter
  itself comes back as a remote edit, so the window stays open while fast
  typing continues - a line break typed then is the common case, not a
  rare one. Not while an IntelliSense list is open (Enter commits it); a
  routed Enter takes nvim's indenting rather than VS smart indent.
  Each of those routed letters comes back as an accepted nvim edit, and an
  accepted edit allows one caret correction in insert mode
  (`CursorSynchronizer.ReapplyAfterEdit`). nvim sends the edit first and its
  cursor push after, so the drain often ran with the cursor from *before* the
  edit and put the caret one letter back - "typed `pr`, the caret jumped onto
  the `r`". Notifications are now numbered in wire order
  (`NvimRpcClient.NotificationSeq`); a remote edit carries its number, and the
  insert-mode correction applies only a cursor report numbered after it
  (waiting up to 250 ms for one), and never while Visual Studio edits are
  still in flight to nvim (`BufferMirror.HasLocalEditsInFlight`) - then nvim's
  cursor is behind the typist by definition.
- `.` cannot ride nvim's redo record: it is keystroke-based, and insert-mode
  typing never arrives as keystrokes (insert passthrough), so for any change
  that passes through insert (`cw`, `cgn`, `ci"`, `o`, ...) the record holds
  the operator and an EMPTY insertion - native `.` deleted the next target
  and inserted nothing. The companion reconstructs such changes instead:
  `vim.on_key` + `ModeChanged` recover the change keys (the `n:no`
  transition marks where the operator starts, separating `cw` from the
  motions typed before it), and the inserted text is read off the buffer
  through a bracket opened at the insertion point (`ins_begin`/`ins_end`).
  The `.` mapping feeds the change keys (nvim's own semantics find the target),
  reads the insertion point off the `*:i` that fires during the feed, and
  writes the text with `nvim_buf_set_text` - all in normal mode, because
  feedkeys cannot hold insert once its input runs out. Falls back to native
  `.` for changes that never entered insert, visual-mode changes,
  replace-mode sessions, and once the buffer's changedtick has moved on
  (some other edit owns redo then). Only a change nvim made itself counts
  as moving on: a write the mirror makes for Visual Studio (`apply_spans`,
  `set_all_lines`) carries the recorded change's tick along, because `u`
  and `<C-r>` run against Visual Studio's history and come back exactly
  that way - without it, change, `u`, `.` fell back to native redo and
  deleted the next target, inserting nothing. Register prefixes are
  dropped from the replayed keys. The bracket is two positions carried through every buffer
  change of the session by an `on_bytes` listener attached for the session
  only: text written at its end extends it, changes before it shift it,
  and what it spans at insert leave is what was inserted - typed as keys
  or written by the mirror. It must never be measured by the cursor, which
  is what the first version did (slice from the cursor at entry to the
  cursor after leave) and why issue #37's reports existed: an insert
  mapping that moves after leaving (`imap <Down> <Esc><Down><Right>`)
  captured a line and a half, a caret push ahead of its edit one character
  too many, no caret push before `<Esc>` nothing at all, and a caret that
  jumped mid-insert a whole buffer span (observed live as a 92-line
  insertion per match). A change replacing a span that reaches across an
  edge of the bracket (a mirror resend, a whole-line rewrite) taints the
  session: the change is recorded as unrepeatable, a warning is echoed,
  and `.` refuses it rather than falling back to native redo, which holds
  the keys with an empty insertion. Over 50 lines or 8000 bytes is refused
  the same way. Text written exactly at the bracket's start counts as
  inserted, whoever wrote it. `tests/dot_capture_tests.lua` drives these
  cases over RPC with `apply_spans` and `set_cursor`, as the extension
  does.
- Macros had the same hole (the register records keys; VS typing is not
  keys: `qa cw <typing> <Esc> q` recorded `cw<Esc>`). While recording, the
  companion logs the typed form of every key (`vim.on_key`'s second
  argument, exactly what the register stores) and marks each insert
  session; its text comes from the same bracket `.` uses. On `RecordingLeave` each
  session's keys are replaced by `<C-r><C-o>="..."` - CTRL-R CTRL-O inserts
  literally with no auto-indent, and the Vimscript string escapes every
  byte outside printable ASCII (a raw 0x80 in a register reads back as a
  special key). The rewrite happens only when the log can be placed
  in nvim's register without doubt; otherwise the register is left as recorded
  and a warning is echoed. From 0.13 on the log has gaps: `vim.on_key` never
  hears the keys a mapping reads with `getchar()`, so `mr_align` fills them in
  from the register.
  Replace-mode sessions are not rewritten. `tests/macro_insert_tests.lua`
  drives a child nvim over RPC, as production does: a feedkeys harness
  cannot mix typed and untyped keys (the typed mark covers the front of the
  typeahead, not a chunk).
- `vsneo.multi_edit()` is the same replay looped over a stored match set:
  arming saves every match of `@/` (so `/foo` and `*` both work) as an
  extmark, and the next captured insert-change replays at every other
  stored position on Esc. Extmarks track through the edits, so positions
  stay honest as earlier replays shift the buffer, and iterating a stored
  list instead of re-searching means a replacement that itself matches the
  pattern cannot loop. One-shot per arming; undo is per replay pass.
- Multiple carets are Visual Studio's, for the length of one insert
  session: typing is plain insert passthrough, so it lands at every caret,
  IntelliSense included, one multi-span edit per key. Three ways in, one
  session (`Editor/Cursor/CursorSynchronizer.MultiCaret.cs`):
  `vsneo.multi_caret(where)` (every match of `@/`, collected with
  `matchbufline` - whole-line context, so `\zs` and lookbehinds hold, and a
  width even for a zero-width match; smartcase applied by hand); blockwise
  visual `I`/`A`/`c` (`vsneo.block_carets`, a caret per line by display
  column, Vim's short-line rules); and Visual Studio's own gestures in
  normal or visual mode (Ctrl+Alt+click, Shift+Alt+./;, Shift+Alt+arrows),
  seen as `MultiSelectionSessionChanged` on the broker, which call
  `vsneo.vs_carets()` to put nvim into insert. nvim-found carets arrive as
  `vsneo_multi_carets` [primary, flat {row, start byte, end byte, pad},
  buffer path] - dropped when the active view shows another document - and
  wait for the mode cache to read Insert - the notification and the mode
  push are separate messages, and selections placed in normal mode are
  cleared by the next caret pass. Gesture carets are held while nvim gets
  there (one second at most). `HoldForMultiCarets` then keeps every caret
  pass off the view until insert ends, when the ordinary `ResetSelection`
  drops the extras. A's padding (pad > 0) and c's deletion (pad -1) are made
  Visual Studio-side in one edit after insert began, so `InsertUndoGroup`
  takes them into the insert's one `u`; they must never go through nvim
  (`cgn`, nvim's own block change): a pending remote edit routes typed text
  through nvim, which has one cursor. Shift+Alt+. with no selection first
  selects the word - a single selection - so the command filter flags the
  add-a-caret commands (`Editor/Keys/CaretCommands.cs`, resolved by name at
  load, compared by GUID/ID in `Exec`) and a single selection made under
  that flag starts the session too. From a plain caret in normal mode (and
  repeated in the session it started) those two commands are VSNeo's own
  instead (`TryCaretCommand`): whole words, as `*` matches
  (`Editor/Cursor/WholeWordMatches.cs`, unit-tested) - Visual Studio's match
  text, so `CreateDucks` took `ScenarioCreateDucks` too. With an explicit
  selection they stay Visual Studio's. While a session is live the user's
  insert mappings stand down (`InsertKeyDecision.ShouldClaimInsertMap`, both
  key paths): a hard-mode `imap <right> <esc><right>` left insert on the very
  key that collapses the selections to their ends, dropping every caret.
  Blockwise visual is never taken for a gesture: its ragged-`$` draw uses
  the broker itself (it sets a view property, `RaggedBlockKey`, and a
  selection change under it - or inside the mirror's drain or `u`, counted
  by `CursorSynchronizer.TextDrivenDepth` - is never read as a gesture).
  `.` refuses such a session (`dr.multi_caret`, recorded as rejected):
  native `.` would redo the change *before* it, since `startinsert` records
  nothing. A macro does not record it. Block `c` yanks the block first
  (`"1y` with the numbered registers shifted, or `"xy`), as native `c` does.
  The request is tagged with the hub's `ModeSequence` it belongs to and
  dropped once later; a live session ends when the sequence moves (Esc and
  `o` in one burst both read Insert). While nvim has cursors or a request is
  armed and no carets are placed yet, typed text is held in the key path
  (`TryHoldTyping`) and typed at every caret once they are, instead of being
  routed through nvim, which has set its cursors aside by then.
- nvim's own multiple cursors (`:h multicursor`, Neovim 0.13, extmarks
  in the `nvim.multicursor` namespace) ride the same session
  (`110-multi.lua`, `Editor/Cursor/MCursorAdornment.cs`). Normal-mode
  commands cascade inside nvim and come back as remote edits, one
  `on_lines` event per cursor. The cursors are pushed as `vsneo_mcursors`
  [path, flat {row, byte col}] and drawn as blocks; an insert entered with
  cursors (checked scheduled after `*:i`: `cw`'s cascaded deletions run
  just after the `no:i` ModeChanged and are done by then, and are on the
  wire ahead of the request) sends their positions as `vsneo_multi_carets`.
  Not every command has cascaded by then. nvim holds `o`/`O` and linewise
  changes (`cc`, `S`, `Vc`, `cj`) back until a key is typed, and Visual
  Studio's typing is none, so `mc_nudge` types an `X` and
  takes it out with an edit (a `<BS>` joins lines where `cj` or `cip` left
  several cursors on one spot). With a count (`3s`,
  `2cw`, `3A`) it waits for `<Esc>`: the insert stays at the main cursor and
  says so. `<Esc>gi` does not force it (tried: the atoms merge and the other
  cursors are skipped). At `<Esc>` 0.13 then reports `n:i`, `i:n` for a
  session begun with cursors; `.` and macro capture must not take that for a
  new insert (`cursors` on the candidate and on `mr.open`).
  `tests/multi_caret_native_tests.lua` compares every such command, and
  blockwise `I`/`A`/`c` across tabs, with a bare nvim.
  nvim's cursors are set aside in `vsneo_mcursor_keep` (right-gravity, so
  they track the typing) for *every* insert, the companion's own sessions
  included: nvim mirrors the mirror's write at the primary onto live
  cursors, so Visual Studio carets that already typed everywhere would land
  twice. They come back a tick after `InsertLeave` (nvim's `<Esc>` moves
  cursors left after the autocmd), one column left. Verified over RPC
  against 0.13 (`tests/mcursor_cascade_tests.lua`, which skips on
  older nvim); not yet in Visual Studio. Open: a cascade's per-cursor events
  share one VS undo step only if one drain takes them all.
  0.13 also removed `BufModifiedSet` (`OptionSet` `modified` replaces it);
  the companion uses it only where it exists.
- `$` in blockwise visual runs to the end of every line. The companion reads
  that state off `curswant == v:maxcol` and flags it in `vsneo_state`;
  `CursorSynchronizer.ApplyRaggedBlock` then draws one selection per line
  through the multi-selection broker (`ITextView2.MultiSelectionBroker`),
  skipping lines shorter than the block's left edge, as Vim does. The broker
  draws an insertion point per line, so the ragged block shows multiple carets
  where Vim shows one - the region itself is exact. Without the broker the
  rectangle fallback draws to the cursor's column instead.
- `ext_messages` `msg_show` content and `msg_showcmd` partial commands (`d2`,
  `"ay`) are drawn in the shell status bar, right of the mode badge
  (`ModeStatusBarItem`); `msg_showmode` is not shown, the badge says it. They
  were a margin under every view until that margin, appearing on the first
  key of `dd` or `zz`, turned out to resize the view - and nvim's window -
  on every operator. `cmdheight` is read, not applied: nvim's stays 0 (its
  rows shortened nvim's window against Visual Studio's view, and every
  scroll landed that many lines off), and the companion pushes the value
  asked for as `vsneo_cmdheight`, which only raises the pager threshold.
  Output longer than three lines (or `cmdheight`, if more) (`:map`, `:set
  all`, `:ls`) and the `:messages` history (`msg_history_show`)
  go to `MessagePager` instead: an overlay at the bottom of the focused view
  with a close button, which owns the keys while open (Vim's more prompt:
  `j`/`k`, Space/`b`, `g`/`G`; `q`, Escape and Enter close; any other key
  closes it and carries on). nvim never sends `msg_clear` after a `list_cmd`,
  so the margin used to grow into a full-screen pane nothing closed, and the
  first `q` tried there started a recording. The hub's `PagerText` ends only
  on `ClosePager`, never on `msg_clear`.
- `"` in normal/visual mode opens the register peek (`PeekPopup.cs`):
  the key still goes to nvim, and a fire-and-forget `vsneo.registers()` call
  collects the contents in one round trip. Dismissal rides `ShowCmdChanged` -
  nvim clears showcmd when the pick resolves or Escape aborts it - so the key
  path never tracks the popup. Fast typists are guarded by re-checking ShowCmd
  when the reply lands.
- Search highlights are drawn by `SearchHighlightAdornment`. nvim computes the
  matches (`vsneo.lua` uses `vim.regex` so Vim syntax works unchanged) and sends
  them as `vsneo_search_matches`; the extension draws background rectangles for
  the visible lines. Highlights appear only in the focused view. While the
  cursor is on a match, the same adornment draws a `[current/total]` chip at
  the end of that line (nvim-hlslens style): the count is the current match's
  index in the sorted match list the extension already holds, so it costs no
  round trip. Hidden in insert/replace; `vim.g.vsneo_search_count = false`
  turns it off (an optional fourth value on `vsneo_highlights`).
  The buffer-wide part of that count (`vsneo_search_count`, a `searchcount()`
  walk, ~38 ms on a 20k-line file) is the costliest step of a scan, so it is
  cached per buffer state, pattern and anchor and skipped while the chip
  cannot show (insert, replace, chip off); the skipped count is settled when
  insert ends. The scan itself is one `matchbufline()` call over the window
  plus a margin.
  `Editor/ScrollbarMarkTagger.cs` puts the same matches (one tick per line,
  only for the document nvim is searching in) and nvim's marks on Visual
  Studio's vertical scrollbar as `OverviewMarkTag`s; the colors are two
  EditorFormatDefinitions, editable in Fonts and Colors. Marks arrive as
  `vsneo_marks` [path, list]: setting one fires no event, so the companion
  re-checks `getmarklist()` 40 ms after any key (`vim.on_key`), edit or
  buffer switch, and sends only a changed list. The tagger is shared per
  buffer and reference-counted: each tag aggregator disposes its own, and
  the last one unhooks it from the hub.
- Relative line numbers are drawn by `RelativeLineNumberMargin`, which follows
  nvim's `'relativenumber'`/`'number'` (live via `vsneo_linenumbers`), overridden
  by Tools > Options > VSNeo. Each number is shaped once and cached; repaints
  happen on a caret-line change or when a layout changes what is on screen
  (a render fingerprint: first visible line, line count, caret line, geometry),
  so insert-mode typing on one line repaints nothing. The cursor line's number
  is bold, left-aligned when absolute, and in the mode color while
  `vsneo_mode_line` is on. The stock line-number margin is hidden while it draws.
- Cursor effects (`vsneo_cursor_vfx_mode`) are classes on `ICursorEffect` in
  `Editor/Effects/`, registered by name in `CursorEffectRegistry`; the trail's
  frame loop drives them through `CursorEffectHost` (jump, typed-character,
  mode-change and focus triggers, all fired at frame time). How to write one:
  `docs/cursor-effects.md`. Effects fade through `CursorEffectContext.Tint`
  (cached translucent brushes), never `PushOpacity`: WPF gives every opacity
  push an offscreen layer, and one per particle per frame made typing and
  motion visibly sluggish. Screen-sized effects skip single steps (`IsStep`),
  since every typed character and `j` fires `OnJump`.
- Every user-facing option (`vsneo_*` variables, commands, default mappings,
  forced options, environment variables) is listed in `docs/options.md`; keep
  it current when adding one. `vim.g.vsneo_dnd` / `:VSNeoDnd` switches every
  animation and effect off at once - it overrides what the companion sends,
  the user's settings are untouched. Presets (`vim.g.vsneo_preset`,
  `:VSNeoPreset`) are read-through: every setting goes through `opt()` in
  `vsneo.lua` (the user's `vim.g` value, else the active preset's), and a
  preset is never written into `vim.g`, so switching leaves nothing behind.
  A preset chosen live with `:VSNeoPreset` wins over the rc instead: every
  key any preset defines (`LOOK`) comes from it, until `:VSNeoPreset none`
  or a `:source` of the rc.
- `number`/`relativenumber` are window-local, and nvim restores a buffer's
  remembered window options on a switch without `OptionSet`: a buffer shown
  before the rc ran came back with `number` off and the margin drew 0 on the
  cursor line. The companion re-applies the global (`:set`) values on every
  `BufWinEnter` and re-sends on `SourcePost`.
- `ModeLineTint` washes the cursor line in the mode's color (modes.nvim),
  opt-in via `vsneo_mode_line`; colors are `vsneo_cursor_color`'s per mode.
- A view focused before nvim finishes starting used to leave the key processor
  swallowing motions into nvim's startup buffer while the editor appeared
  frozen. `TextViewCreationListener` now queues those views and attaches them
  when the session becomes ready.
- AltGr characters (`}` `@` `[` `]` `|` `~` `\` on German, French, Nordic
  layouts) arrive as TextInput with Ctrl+Alt held. `KeyEncoder` leaves the
  chord unclaimed in PreviewKeyDown, so TextInput fires and sends the produced
  character to nvim like any other; only a non-printable Ctrl+Alt result is
  left to Visual Studio. Before, AltGr text overwrote the file in normal mode.
- A count or register prefix before `u`/`<C-r>` (`3u`, `"au`) is dropped with
  an `<Esc>` when the cached showcmd is non-empty: the undo runs VS-side, so
  nvim never saw the key that would have consumed the count, and the next `j`
  moved three lines. The count does not repeat the undo.

## Measuring snappiness

`Infrastructure/Perf.cs` writes four kinds of line to `%TEMP%\vsneo.log`,
cheap enough to stay on (the `cursor hop` line is `CursorSynchronizer`'s):

- `key->caret over 25 moves: p50 .. p95 .. max ..` - from a key sent to nvim
  (`NvimSession.Input`) until the caret lands for it. What the user feels.
  Percentiles, not averages: one stall among twenty fast moves averages to
  "fine" and feels terrible.
- `cursor hop over 25 motions: avg .. max ..` - the UI-thread share of that:
  nvim's report arriving until the caret moves. When it tracks key->caret,
  the time is Visual Studio's UI thread, not nvim or the pipe.
- `slow ui: <Class.Method> took N ms` - one of our UI-thread handlers ran
  past a 60 Hz frame (16 ms). Each handler opens with
  `using var perf = Infrastructure.Perf.Time("Class.Method");` - a struct,
  no allocation; add it to any new LayoutChanged / frame / key handler.
- `ui stall: UI thread unresponsive for at least N ms` - a watchdog probe
  posted at Send priority every 200 ms waited over 100 ms. A stall with no
  `slow ui` line of ours just before it was Visual Studio's own work.
- Either line ends in `(N gen2 GC during)` when a full garbage collection
  landed inside the measured span: that pause stops every thread and was
  the heap's, not the handler's. Chase allocations, not the named method.
  With no gen2 in the span it says `(N gen0/1 GC during)` instead: shorter
  pauses, charged to whichever handler allocated last.

Per-view components subscribe to hub events that fire on every key (mode,
showcmd). A view without focus must not post UI-thread work for them: each
open document used to queue its own item per mode change, and the caret hop
grew with the number of open files. Track focus in a volatile field set from
`GotAggregateFocus`/`LostAggregateFocus`, skip the post when unfocused, and
catch up on focus gain (see `ModeLineTint`, `CursorTrailAdornment`).
Anything the focus events call must read that field, never
`HasAggregateFocus`: inside `GotAggregateFocus` the property can still
read false. `CustomCursorAdornment` did, and with Visual Studio's caret
hidden in its favor, a stale false on the way back in (closing the Seeky
picker) left no cursor at all until the caret next moved.

The first log read with these lines said the caret was not slow, it was
queued: `cursor hop` (UI-thread share) was as large as `key->caret`, and our
handlers rarely logged `slow ui`. Everything was posted at
`DispatcherPriority.Input`, which WPF runs *below* Render and Normal - the
caret waited out every layout pass and Visual Studio's own foreground work.
Keystroke responses (caret, nvim's scroll, remote edits, VS-side `<C-w>`) now
post at `Infrastructure.UiPriority.KeyResponse` (Send), everything else at
`UiPriority.Decoration`. Keep KeyResponse handlers cheap and coalesced, never
run a Visual Studio command there, and keep the caret and remote edits at the
same priority so they apply in wire order.

## Known landmines

- **`Edit.Paste` is two gestures.** Visual Studio routes the Ctrl+V chord and
  the context menu's Paste item (also Shift+Insert, `:Vsc Edit.Paste`) through
  `VSStd97CmdID.Paste`, so the command alone cannot say which was meant. Telling
  them apart by mode alone claimed the menu's paste as the chord: right-click,
  Paste put nvim into blockwise visual instead of pasting - and a mouse selection
  is exactly what leaves nvim in visual mode, so the menu looked dead right when
  it was most likely to be used. `Editor/Keys/PasteDecision` keys the decision on
  whether Ctrl is down: the chord is `<C-v>`, a command is nvim's paste, sent as
  `nvim_paste` with Visual Studio's clipboard so the text lands at nvim's cursor
  (replacing the selection in visual mode, cancelling an operator first) and both
  sides agree where it went. Insert, replace and the command line keep Visual
  Studio's paste - replace and the command line through their own paths.
  `:Sethandler p n:ide` still hands the menu's paste back to Visual Studio.

- **The companion has a protocol version.** `Lua/vsneo.lua` returns
  `NvimProtocol.Version` from its chunk, and `NvimSession.StartAsync` checks it
  after `nvim_exec_lua`. Bump both together when the rpcnotify/rpcrequest
  contract changes: a stale `vsneo.lua` beside a new DLL then fails the start
  with a clear message instead of half-working.

- **nvim stdio does not work from .NET on Windows.** `Process` with
  `RedirectStandardInput/Output` creates *synchronous* anonymous pipes. nvim's
  stdio is libuv-backed and wants overlapped handles, so `--embed` over redirected
  stdio dies ~100ms after start: exit code 1, empty stderr, not one byte written.
  The same nvim answers perfectly over a shell pipe or a file, so this reads as a
  bug in your encoder for as long as you let it. Fixed by `--listen` onto a named
  pipe plus `NamedPipeClientStream` with `PipeOptions.Asynchronous`. Do not
  "simplify" this back to stdio.

- **MessagePack version conflict.** *(resolved - keep it that way.)* VS loads its
  own `MessagePack.dll` in-process, and a VSIX that ships a second copy fails as
  unrelated MEF composition errors that never mention MessagePack. `Nvim/MsgPack.Reader.cs`
  now owns the subset nvim needs, so the VSIX ships `VSNeo.dll` and nothing else.
  Reintroducing the package also drags back eight transitive assemblies
  (`System.Memory`, `System.Collections.Immutable`, `System.Runtime.CompilerServices.Unsafe`
  and friends) that collide with VS internals far more readily than MessagePack does.
- **A null `changedtick` is not an edit.** `nvim_buf_lines_event` carries
  `v:null` where the tick goes when only the *display* changed - which is what
  `'inccommand'` does while you type `:%s/foo/bar/`. It really edits the buffer,
  shows you the result, and reverts it. The revert is not a buffer change and
  emits no event, so applying the preview writes it into the real file and
  leaves it there. `BufferMirror.OnRemoteLines` drops null-tick events, and
  `vsneo.lua` sets `inccommand=''` so they are never sent. Verified against real
  nvim: the preview arrives, and `ToLong(null)` returning -1 was one missing
  guard away from corrupting a source file.

- **One nvim buffer, one writer.** `BufferMirror.Registry` deliberately shares an
  nvim buffer between every `ITextBuffer` for the same path - that is what fixed
  the E95 name collision. What it must never share is two *live* mirrors: VS
  hands out a fresh `ITextBuffer` whenever a document is reopened, and both
  mirrors then repaired drift against the same nvim buffer, each resending its
  own snapshot over the other's every 500ms. Observed on an idle editor: 57
  lines against 31, alternating at 2Hz for ninety seconds. Always construct
  through `BufferMirror.ForDocument`, never `new`.

- **nvim's rpcrequest blocks nvim until the extension answers.** The
  companion asks Visual Studio questions with `vim.rpcrequest` (the Roslyn
  text objects), and nvim's whole main loop waits - every key - until the
  reply. `NvimRpcClient.AnswerRequestAsync` therefore always answers: the
  handler's result, its exception as an error, or a timeout error after
  three seconds. The handler runs on the thread pool, never on the read
  thread (which must keep reading) and never on the UI thread from there. Use
  rpcrequest only on keys where a round trip is acceptable (operator-pending,
  motions), never per typed character.
- **Roslyn is compile-only.** `Microsoft.CodeAnalysis.CSharp` and
  `.EditorFeatures.Text` are referenced with `ExcludeAssets="runtime"`:
  Visual Studio loads its own Roslyn, and a second copy in the VSIX is the
  MessagePack trap again. After touching package references, list the VSIX:
  it must hold `VSNeo_Extension.dll` and no other assembly.
- **Count a write as in flight before sending it, never after.** nvim echoes
  every write back as an `nvim_buf_lines_event`, and `BufferMirror.IsOwnEcho`
  recognises it by its tick once the write's reply has recorded that tick -
  but the echo usually arrives *before* the reply, and until then the only
  thing marking it as ours is `_inFlight > 0`. The echo is handled on the RPC reader
  thread and can land between the send and the increment. The old write path
  sent the spans and only then called `TrackWrite`, which opened exactly that
  window: the echo of a typed character logged `accepting nvim edit ...
  inFlight 0`, was applied into Visual Studio a second time on top of the
  text it came from, and the drift repair then made the damage permanent
  (VS's text wins). Observed live, intermittently, as `cw` + fast typing
  landing "tach" at the start of the next line, and as one Enter doubling a
  line. `TrackWriteAsync` now raises the count and *then* invokes the
  write's delegate; route every write to nvim's buffer through it, and never
  issue a write first and track it afterwards.
  An event above the recorded tick while a write is still in flight is
  ambiguous - its echo ahead of the reply, or nvim's own edit right behind the
  reply, whose tick-recording continuation runs on the thread pool. It is
  parked, in wire order, and re-classified by tick when the count reaches zero
  (`ReleaseParked`); dropping it lost the edit (`a<Esc>x`, x undone by Verify).

- **`nvim_buf_detach_event` arrives unannounced.** nvim unhooks the channel
  whenever a buffer is unloaded or reloaded and says nothing further, so a
  mirror that ignores it keeps running against a buffer it no longer hears from
  and every operator silently stops arriving. `OnRemoteDetached` reprimes.

- **Byte vs char columns.** nvim columns are UTF-8 byte offsets; VS wants UTF-16
  char offsets. All conversion lives in `ColumnMapper`. Test with emoji and
  accented Latin early.
- **Undo ownership.** Two undo stacks is unwinnable. VS's `ITextUndoHistory` is
  authoritative; `u` and `Ctrl+R` are intercepted in `VsNeoKeyProcessor`
  (normal mode only) and executed against the view's history, never forwarded
  to nvim. We give up nvim's undo tree to keep undo-a-Roslyn-rename working.
  This is load-bearing, not a preference: nvim's undo tree reaches back to the
  mirror's initial *empty* buffer, so a forwarded `u` walks it down to nothing
  and the mirror applies every step into VS - which is how pressing `u` once
  too often emptied whole files before the interception existed.
  One Vim step is one VS step, except across an insert session: Vim undoes
  `c3wXYZ<Esc>` in one `u`, and here the deletion is one VS step and the
  typing several. `Editor/InsertUndoGroup.cs` records the buffer *state*
  (`ReiteratedVersionNumber`, which names the same text again after an undo)
  at insert entry and exit - the mirror begins it on the mode push or, for a
  change command whose deletion lands first, in the drain - and `u`/`<C-r>`
  walk VS's steps between the two states when the buffer sits exactly at one
  of them. Nothing is held open: a transaction held open across the session
  (1.6.2) could not be completed in the shell-backed document history, and
  an open transaction refuses Undo. The walk stops at the first step that
  does not move the state the way undo must, so a history numbered otherwise
  degrades to the old single step.
  Because undo runs here, `UndoRedo` also captures what it changed (the
  buffer's `Changed` events fire synchronously inside `Undo`/`Redo`) and
  hands the spans to `UndoFlashAdornment` (highlight-undo.nvim style), which
  draws them per laid-out line on `LayoutChanged` - the view scrolls to the
  undo after the call, so a one-shot draw would paint the old screen.
  `vim.g.vsneo_undo_flash = false` turns it off.
  One `u` replays several primitive changes, each raising `Changed`; the
  mirror holds them (`BufferMirror.BeginUndoBatch`/`EndUndoBatch`, counted as
  in flight throughout) and sends one `apply_spans` call, 1000 spans at most
  per call, while `CursorSynchronizer.BeginCaretHold` keeps the caret moves
  in between from pushing a cursor at a half-undone buffer.
- **The wider echo check in `ApplyRemoteLines` is shape-gated.** Beyond the
  tick and in-flight accounting, the mirror drops an nvim edit whose text
  already sits at `[first, first + replacement.Length)` - the shape a VS
  `set_text` echoes as ("first..first+1 replaced by k lines"). That check
  must only ever run for `edit.Last > edit.First`: a pure insert (`o`, `O`,
  `yyP`, `first == last`) compares against the line *below* the insertion
  point, and a blank line opened above a blank line, or a line pasted above
  its own copy, matched and was dropped - then the verify sealed VS's copy
  into nvim. The drop is logged (`dropping set_text-shaped echo`); if the
  line never appears over a long soak, the whole check can go. The span and
  text rules themselves live in `Editor/RemoteLineEdit.cs`, with a test row
  per case - add a row before changing a rule.
- **VS global keybindings** win before the key processor sees some chords.
  `Ctrl+[` is the classic casualty. Handle
  `IVsFilterKeys2.TranslateAcceleratorEx` or remove the conflicting bindings.

## Build

Windows, extension development workload. The solution is `.slnx`, so VS 2022
17.14+ or VS 2026 — earlier 17.x cannot open it.
F5 launches an experimental instance (`/rootsuffix Exp`).
Set `VSNEO_NVIM_PATH` if `nvim.exe` is not on PATH.

    msbuild VSNeo.slnx -restore -p:Configuration=Debug

The tracked `source.extension.vsixmanifest` holds the last released version.
`install-local.ps1` passes `-p:BumpVsixVersion=true`, which bumps a copy in
`obj/` (so the working tree stays clean); CI stamps the tag's version, or the
last tag's version with the run number in the revision for master builds.

Tests, two kinds. The companion's Lua suites (`tests/*_tests.lua`, run by
`tests/run-tests.ps1`) drive a real headless nvim. The extension's plain C#
- `Nvim/MsgPack.Reader.cs` (codec and stream framer, with Writer.cs and StreamReader.cs), `Infrastructure/ColumnMapper.cs`,
plus `NvimStateHub.cs`/`Log.cs` that the framer calls into - is compiled from
the same source files into a .NET 8 xunit project and runs anywhere, Linux
included, no Visual Studio needed:

    dotnet test tests/dotnet/VSNeo.Tests

It links the files rather than referencing the net472 assembly, so the code
under test is the shipped code. `Stubs/TextStubs.cs` supplies the few
`Microsoft.VisualStudio.Text` members ColumnMapper touches; if a linked file
starts using more of the text model, add them there. Link another file into
the project when its logic can run without VS. The project is deliberately
not in `VSNeo.slnx`, so the VSIX build is untouched; CI runs it as the
`unit` job, which gates `build` like the Lua suites do.

Formatting is gated in CI over the solution and both test projects. Run them
from the repo root: `--exclude` resolves against the current folder and
skips every file outside it.

    dotnet format whitespace VSNeo.slnx --verify-no-changes --exclude external
    dotnet format whitespace tests/dotnet/VSNeo.Tests/VSNeo.Tests.csproj --verify-no-changes --exclude external
    dotnet format whitespace tests/dotnet/VSNeo.Benchmarks/VSNeo.Benchmarks.csproj --verify-no-changes --exclude external
