# VSNeo options

Every setting VSNeo reads, in one place. Most live in your Neovim config for
VSNeo; a few are Visual Studio settings or environment variables.

## Where settings go

VSNeo reads one config, whichever it finds first:

| Config | Read | Notes |
|---|---|---|
| `init.lua`, else `init.vim`, in the config directory | at startup | An ordinary Neovim config: `lua/`, `plugin/` and `after/` beside it work, and so does a plugin manager. See [Using your Neovim config](#using-your-neovim-config). |
| `~/.vsneorc`, then `~/.vsneorc.lua` | at startup, only when the config directory has no init file | The original pair, still supported. Vimscript first, then Lua. |

The config directory is `%LOCALAPPDATA%\vsneo` unless
**Tools > Options > VSNeo > General > Config directory** or `VSNEO_CONFIG`
names another, as a full path (a bare name or an unset `%VAR%` falls back to
the default). `~` is your user profile (`%USERPROFILE%`). `:source` of the
file applies every `vsneo_*` setting below live, no restart. A worked example
of every option, plus presets, is in [`examples/vsneorc.lua`](../examples/vsneorc.lua)
(its contents work in `init.lua` unchanged); [`examples/init.lua`](../examples/init.lua)
is a starter with a plugin manager.
What the cursor, motion and effect options look like, with previews:
[`visual-features.md`](visual-features.md).

Settings are `vim.g` variables (`let g:...` in Vimscript). Times are in
seconds, like Neovide's; VSNeo uses Neovide's names with a `vsneo_` prefix, so
a Neovide config ports by renaming.

## Startup, restart and diagnostics

**Tools > Options > VSNeo > General > Neovim path** is the full path to
`nvim.exe`, or to the folder it is in (Neovim's install folder works too: its
`bin\nvim.exe` is used). Empty (the default) uses `VSNEO_NVIM_PATH`, then
`nvim.exe` on `PATH`. A changed path takes effect the next time Neovim starts.

The Neovim path and the config directory are each resolved the same way, and
only the first one found is used - they are never combined:

| Order | Neovim path | Config directory |
|---|---|---|
| 1 | Tools > Options > VSNeo > General > **Neovim path**, when not empty | Tools > Options > VSNeo > General > **Config directory**, when not empty |
| 2 | `VSNEO_NVIM_PATH` | `VSNEO_CONFIG` |
| 3 | `nvim.exe` on `PATH` | `%LOCALAPPDATA%\vsneo` |

Tools > Options is stored per Visual Studio instance: the experimental
instance (`/rootsuffix Exp`) has its own values, separate from your regular
one. An environment variable applies to every instance whose setting is
empty, and Visual Studio reads it when it starts - set it, then restart
Visual Studio. Both values are read once, when Neovim starts.

If Neovim fails to start, the status bar says why. Fix the path and run
**Tools > VSNeo: Restart Neovim** (`Tools.VSNeoRestart` in the Command Window
or Tools > Options > Keyboard): it retries while no document has been attached
yet. After a session that was running and died, restart Visual Studio - the
document mirrors still point at the dead session.

**Tools > VSNeo: Diagnostics** (or `:VSNeoInfo` while Neovim is running) shows
the extension and Visual Studio versions, the nvim path and version, the
protocol version, session state, the last failure and the log path.
`%TEMP%\vsneo.log` holds the full lifecycle log; it rotates to `vsneo.log.old`
at 4 MB.

## Using your Neovim config

The config directory is a real Neovim config directory. By default it is
`%LOCALAPPDATA%\vsneo`, separate from your terminal Neovim, with plugins
installed under `%LOCALAPPDATA%\vsneo-data`. Set **Config directory** (or
`VSNEO_CONFIG`) to any other directory; `%LOCALAPPDATA%\nvim` is your terminal
config itself, plugins included. The setting wins over the variable (see
[Startup, restart and diagnostics](#startup-restart-and-diagnostics)), and the
change applies the next time Neovim starts. `:VSNeoInfo` shows the directory
in use.

VSNeo sources the init file itself, after its own defaults: `vsneo.cmd()` and
the rest of the API exist when your config runs, your mappings win over the
defaults, and the [options VSNeo sets](#options-vsneo-sets-for-you) are applied
again afterwards. The config directory's `ftdetect/`, `plugin/` and `after/` files
run after the init file, as in Neovim. `vim.g.vsneo` is `1` from the very
start - guard on it as you would on `vim.g.vscode`:

```lua
if vim.g.vsneo then return end          -- top of a file Visual Studio must skip
{ 'nvim-lualine/lualine.nvim', cond = not vim.g.vsneo }   -- one lazy.nvim spec
```

To share a whole lazy.nvim config, load only the specs you mark:

```lua
require('lazy').setup(specs, {
  defaults = { cond = vim.g.vsneo and function(plugin) return plugin.vsneo end or nil },
})
-- { 'echasnovski/mini.ai', vsneo = true }
```

**Plugin managers.** lazy.nvim, mini.deps and `vim.pack` work. vim-plug and
packer rely on Neovim loading plugins during its own startup, which has
already happened; use native packages for those plugins
(`%LOCALAPPDATA%\vsneo-data\site\pack\<group>\start\<plugin>`, or the older
`~/.vsneo/pack/...`). `VimEnter` has passed when the config runs and Visual
Studio's documents fire no `BufRead` events, so lazy-load on `VeryLazy`, on
`keys`, or not at all. A first run that installs plugins delays Neovim's
start (Visual Studio stays usable; keys go to it until Neovim is ready), up
to two minutes before the start is reported as failed. Windows the install
opens (lazy.nvim's progress view) are closed once the config has run.

**Environment.** With the default config directory, Neovim's data directory
is `%LOCALAPPDATA%sneo-data` too, not your terminal's `nvim-data`. Its
`site` directory stays readable, so Treesitter parsers installed there still
serve `af`/`if`/`]m`. With **Config directory** set, Neovim runs with
`XDG_CONFIG_HOME` pointing at its parent, and so does everything it starts:
`git` (lazy.nvim's clones) then does not read `~/.config/git/config`. Keep git
settings plugin installs need (a proxy, credentials) in `~/.gitconfig`.

**Which plugins fit.**

| | Examples | Here |
|---|---|---|
| Buffer and motion | surround, text objects (mini.ai), spider, commentary, treesitter text objects | Work. |
| Their own UI | statusline, bufferline, winbar, file trees, pickers, dashboards, which-key, noice | Draw on a grid nothing displays and cost startup time; VSNeo has its own pickers, which-key and command line. The rows a tabline or winbar would take are kept off (`showtabline=0`, `winbar=`), or every scroll would land that many lines off. |
| Insert-mode | completion (nvim-cmp, blink), autopairs, snippets | Do nothing: typing goes to Visual Studio. Their mappings on the typing and completion keys (`<CR>`, `<Tab>`, `<C-Space>`, `<Up>`, ...) are never claimed from Visual Studio (see [Key ownership](#key-ownership)). |
| Own the file | LSP and mason, format-on-save, auto-save, session restore, project rooters | Keep out. They start a second language server on Visual Studio's documents, write edits back into them, or open buffers Visual Studio cannot show. |

A config that throws is reported in the message margin (`:messages` keeps it)
and VSNeo carries on without the rest of it. `:VSNeoInfo` shows which config
was read.

## Do not disturb

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_cmdatom` | `true` | Experimental, nvim 0.13+ only: `.` takes the change's keys from the `CmdAtom` event instead of the companion's own key log. `false` keeps the key log. Read once at startup, after your config. No effect on 0.12. See `docs/experiments.md`. |
| `vim.g.vsneo_dnd` | `false` | `true` turns every animation and effect off at once: trail, effects, smooth scrolling, beacon, custom cursor, glow, mode line. Just Visual Studio's plain caret. Your other settings are kept and come back when it is off. |

`:VSNeoDnd` toggles it live, `:VSNeoDnd on` / `:VSNeoDnd off` set it. A mapping:

```lua
vim.keymap.set('n', '<leader>z', '<Cmd>VSNeoDnd<CR>', { desc = 'Focus: animations off/on' })
```

## Cursor trail

Neovide's cursor animation: the cursor smears from where it was to where it is.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_cursor_animation_length` | `0.13` | Seconds. `0` turns the trail off. (Neovide: 0.150) |
| `vim.g.vsneo_cursor_short_animation_length` | `0.04` | Moves of at most two columns on one line: typing, `h`/`l`. |
| `vim.g.vsneo_cursor_trail_size` | `0.8` | 0..1, how much the trailing corners lag. `0` is a plain slide. (Neovide: 1.0) |
| `vim.g.vsneo_cursor_animate_in_insert_mode` | `true` | Also animate while typing. |

## Smooth scrolling

For scrolls nvim asks for (`<C-d>`, `<C-u>`, `<C-f>`, `<C-b>`, `zz`, `zt`,
`zb`, `<C-e>`, `<C-y>`, far jumps), and for `j`/`k` past the window edge,
which glides with its own, shorter length: a held key retargets the glide
on every repeat, and the view never trails far enough to hide the cursor
line (at most `scrolloff` plus half a row).
The mouse wheel glides on the same spring and length; Ctrl+wheel (zoom),
Shift+wheel and a "one screen per notch" wheel setting stay Visual Studio's.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_scroll_animation_length` | `0.3` | Seconds, also for the mouse wheel. `0` = instant, and Visual Studio's own wheel. |
| `vim.g.vsneo_scroll_edge_animation_length` | `0.1` | Seconds, for `j`/`k` past the window edge. `0` = instant one-line steps. Independent of the length above. Much past `0.15` and a held key outruns the view. |
| `vim.g.vsneo_scroll_animation_far_lines` | `1` | Past one screen, only the last N lines animate, so `G` in a long file is not a slow ride. |
| `vim.g.vsneo_edge_jump` | `false` | `true`: with `scrolloff` 0, `j`/`k` past the window edge jumps half a screen instead of scrolling one line. Read at startup and on `:source`. |
| `vim.g.vsneo_wheel_moves_cursor` | `false` | What a key does after the view is scrolled away from the caret (wheel, scroll bar). `false`: the caret stays where it was, the key acts from it and the view returns there. `true`: Vim's rule - nvim's cursor is moved into the visible window, so `H`/`M`/`L`, `zz` and the next motion work on what is on screen (the caret is not redrawn until that key). Read on every scroll. |

### Scrolling away from the caret

Scroll the view with the wheel or the scroll bar until the caret is off
screen, then press a key. By default the caret has not moved: with it on
line 33, `j` goes to line 34 and the view scrolls back there, and `H`/`M`/`L`,
`zz` and `<C-d>` likewise act on the last window the caret was seen in (the
caret on its top or bottom row, where it scrolled out). An edit at the caret
(`x`, `r`, `.`) brings the view back too; a key that neither moves nor edits
(`zt` with the caret already on the top row) does not. A click in the new
view moves the caret there, as always. With `'scrolloff'` set, slow wheel
notches still push the caret along inside the padding, as before: it is left
behind only once it is off screen, by a fast flick or the scroll bar.

`vim.g.vsneo_wheel_moves_cursor = true` is Vim's own rule instead (the cursor
never leaves the window): nvim's cursor follows the view to its nearest edge,
'scrolloff' rows in, so `H`/`M`/`L` pick a line you can see and `j` continues
from that edge. Visual Studio's caret is not redrawn while you scroll - it
jumps to nvim's cursor on the next key - and scrolling the old line back into
view puts the cursor on it again. This was the only behaviour through 1.9.0.

Set it in the config, or live with `:let g:vsneo_wheel_moves_cursor = v:true`;
it applies from the next scroll.

### Visual Studio owns the viewport (experimental)

`vim.g.vsneo_viewport_owner = 'vs'` (default unset) changes who moves the
view. Normally both sides do: Visual Studio tells nvim what it shows, and
nvim reports every scroll of its own window back, including the ones it
makes just to follow its cursor. With this set, only Visual Studio moves the
view, the way vscode-neovim works:

- nvim's topline is reported only after a command whose purpose is to scroll:
  `<C-d>`, `<C-u>`, `<C-f>`, `<C-b>`, `<C-e>`, `<C-y>`, `<PageUp>`,
  `<PageDown>`, `<S-Up>`, `<S-Down>`, `zz`, `zt`, `zb`, `z<CR>`, `z.`, `z-`,
  `z+`, `z^` (with counts, and also when a mapping of yours runs them).
- Any other move (`j` past the edge, `G`, `n`, `%`, a jump from Visual
  Studio) is revealed by Visual Studio: on screen with its `'scrolloff'`
  padding nothing moves, up to half a screen away it scrolls just far
  enough, further it centres the line, as nvim does for a far jump.
- After a wheel scroll, the next key acts from the caret (as with
  `vsneo_wheel_moves_cursor` off) and the view comes back to it, centred
  when it is far away.
- `vim.g.vsneo_edge_jump` has no effect.
- On a Neovim build with the `'followcursor'` window option (a patch
  proposed to Neovim, not in a release yet), the companion sets
  `'nofollowcursor'` while this is on: nvim's window then never scrolls by
  itself, any change to it is reported, and nvim's cursor stays on the caret
  wherever the view is, so `H`/`M`/`L` always act on what is on screen.
  Without the option the key list above is used. Nothing to configure.

Try it if the view jumps or jitters while you scroll (issue 159). Read at
startup and on `:source`. Feedback is welcome in the issue.

## Jump beacon

A beacon.nvim-style bar that flashes at the cursor after a big jump and when a
document gains focus.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_beacon` | `true` | On/off. |
| `vim.g.vsneo_beacon_min_jump` | `10` | Lines a jump must cover to flash. |
| `vim.g.vsneo_beacon_width` | `40` | Columns. |
| `vim.g.vsneo_beacon_duration` | `0.4` | Seconds. |

## Cursor effects

Off by default, as in Neovide. One name or a list; effects combine.

```lua
vim.g.vsneo_cursor_vfx_mode = { 'matrix', 'sparks', 'flicker' }
```

| Name | Fires on | Looks like |
|---|---|---|
| `railgun` | every move | a curling helix of particles along the path |
| `torpedo` | every move | exhaust puffs thrown back behind the cursor |
| `pixiedust` | every move | sparkles shaken off, falling |
| `sonicboom` | every move | a ring expanding from the destination |
| `ripple` | every move | the cursor's outline rippling outward |
| `wireframe` | every move | a dashed box stretching wide |
| `glitch` | jumps, mode change, focus | red/cyan split copies and tear bars |
| `matrix` | jumps | katakana and 0/1 rain falling from the path |
| `circuit` | jumps | a right-angle neon trace drawn from old to new position |
| `scanline` | jumps across lines, focus | a CRT line sweeping the editor |
| `sparks` | typing | sparks off each typed character |
| `flicker` | mode change, focus | the cursor stutters like a failing neon tube |

"Every move" includes typing and single `h`/`j`/`k`/`l` steps. "Jumps" skips
those: `G`, `n`, `}`, `w`, a click. Previews are in
[`docs/cursor-vfx/`](cursor-vfx/). Unknown names are ignored. Writing your own
effect: [`docs/cursor-effects.md`](cursor-effects.md).

Tuning (Neovide's names and scales):

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_cursor_vfx_opacity` | `200.0` | 0..255. |
| `vim.g.vsneo_cursor_vfx_particle_lifetime` | `0.5` | Seconds. `matrix` rain lives twice this. |
| `vim.g.vsneo_cursor_vfx_particle_highlight_lifetime` | `0.2` | Seconds, for the one-shot effects (rings, flashes, sweeps). |
| `vim.g.vsneo_cursor_vfx_particle_density` | `0.7` | Particles per line of travel, scaled. |
| `vim.g.vsneo_cursor_vfx_particle_speed` | `10.0` | |
| `vim.g.vsneo_cursor_vfx_particle_phase` | `1.5` | `railgun` only: how fast the helix turns along the path. |
| `vim.g.vsneo_cursor_vfx_particle_curl` | `1.0` | `railgun`, `torpedo`: how much particles keep turning. |

## Custom cursor

Off until `vsneo_cursor_style`, `vsneo_cursor_blinking` or `vsneo_cursor_color`
is set. Then VSNeo hides Visual Studio's caret and draws its own. Unset them
(and `:source`) to get Visual Studio's caret back.

With none of them set, one position is still drawn by VSNeo: in normal and
operator-pending mode, an empty line or the end of a line, where Visual
Studio's block caret has no character to cover and shrinks to a bar. VSNeo
draws a one-column block there instead, in the theme's caret color and
blinking like the caret, so the cursor shape always says which mode you are in.
Visual mode does the same: on an empty line, or after `$`, the block marking
the cursor end of the selection is drawn one column wide past the last
character.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_cursor_style` | see below | A string sets normal mode; a table sets any of `normal`, `insert`, `replace`, `visual`, `operator`, `cmdline`. |
| `vim.g.vsneo_cursor_blinking` | `'blink'` | VS Code's `cursorBlinking`: `'blink'`, `'smooth'`, `'phase'`, `'expand'` (shrinks to its centre), `'solid'`. |
| `vim.g.vsneo_cursor_color` | theme caret | `'#rrggbb'` or a highlight group name (its background, else its foreground). One value for every mode, or a table per mode like the style. A group name follows `:colorscheme`. |
| `vim.g.vsneo_cursor_glow` | off | `true` (12 px) or a blur radius, 0..60 px: a neon halo in the cursor's color. |

Styles: `'block'`, `'block-outline'`, `'line'`, `'line-thin'`, `'underline'`,
`'underline-thin'`. Defaults per mode: normal `block`, insert `line`, replace
`underline`, visual `block`, operator-pending `underline`, cmdline follows
normal. In visual mode the selection's cursor block is the cursor.

The trail, effects, beacon and mode line all use the cursor's current color,
and the command-line popup takes the `cmdline` color (normal's, unless a table
names `cmdline`) for its border, label, prompt and cursor. Without a color the
popup uses its own palette: blue commands, amber search, cyan Lua, purple
substitute.
Color palettes (Night City, Neon Tokyo, Netrunner, Blade Runner, Vaporwave)
are in the sample rc.

## Mode line

A modes.nvim-style wash of the current mode's color on the cursor line.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_mode_line` | `false` | On/off. Colors come from `vsneo_cursor_color` per mode; uncolored modes use teal (insert), red (replace), purple (visual), amber (operator-pending), and normal stays plain. |
| `vim.g.vsneo_mode_line_opacity` | `0.12` | 0..1. |

While it is on, the cursor line's number in the line-number margin also takes
the mode color.

## Line numbers

VSNeo's margin follows Neovim's own options, live:

| Option | |
|---|---|
| `vim.o.relativenumber` | Relative numbers in the margin. |
| `vim.o.number` | With `relativenumber`: the cursor line shows its absolute number, bold and left-aligned. Without it the cursor line shows `0`, as in Vim. |

Use `:set` / `vim.o`. Per-buffer `:setlocal` values do not stick: there is
one margin setting, re-applied on every buffer switch.

`:set number relativenumber` gives hybrid numbering: absolute on the cursor
line, relative elsewhere.

**Tools > Options > VSNeo > Editor > Relative line numbers** overrides the
margin without changing Neovim's options:

| Setting | Margin | Cursor line |
|---|---|---|
| `FollowNeovim` (default) | while `relativenumber` is on | absolute if `number`, else `0` |
| `AlwaysOn` | always | absolute if `number`, else `0` |
| `Hybrid` | always | always absolute |
| `AlwaysOff` | never (Visual Studio's own numbers) | |

While VSNeo is disabled (`:VSNeoToggle off`), the margin is off.

## Search and highlight colors

nvim draws nothing here, but its highlight groups color what VSNeo draws, and
follow `:colorscheme`:

| Group | Colors |
|---|---|
| `Search` | all matches of the last search, while `hlsearch` is on |
| `CurSearch` (else `IncSearch`) | the match under the cursor |
| `IncSearch` | the match while typing `/` |

```vim
hi Search guibg=#3a3a00
```

`:nohlsearch` clears the highlights; `:set nohlsearch` turns them off.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_search_count` | `true` | A `[current/total]` chip at the end of the line while the cursor is on a match (nvim-hlslens style). The total counts the whole buffer; a `+` means the count was cut short in a very large file. Hidden in insert and replace. `false` turns it off. |

The highlights themselves, and the ticks on the vertical scrollbar, cover the
visible lines plus a margin of at least 200 lines each way, and are rescanned
as you scroll; the chip's count is the only whole-buffer figure.

## Jump labels

`s` is Vim's own command (substitute a character, the same as `cl`), so the
labeled jump does not take it unless you ask. Set the option in your rc; it is
read once, after the rc, and a mapping of your own on `s` wins. To keep `s`
and still have the jump, bind `vsneo.jump()` or `vsneo.jump_words()` to
another key instead.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_s_jump` | off | `'flash'` (or `true`): `s` is the flash.nvim-style jump - type characters to narrow the visible matches, then the label. `'words'`: `s` is the EasyMotion / PeasyMotion-style jump - every word start in the window is labeled at once, one key for the nearest words and two for the rest. While a macro records or runs, `s` is Vim's own either way. |
| `vim.g.vsneo_jump_char_window` | `false` | `f` / `F` / `t` / `T` label matches across the visible window, as flash.nvim's char mode does, instead of on the cursor line only. See the default mappings below. |
| `vim.g.vsneo_jump_backdrop` | `true` | Dim the text being searched while flash-style labels are up (`s` in `'flash'` style, `f`/`F`/`t`/`T`). The word jump never dims. |

```lua
vim.g.vsneo_s_jump = 'words'
-- or, leaving s alone:
vim.keymap.set('n', '<leader>j', function() vsneo.jump_words() end, { desc = 'Jump to a word' })
```

## Undo flash

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_undo_flash` | `true` | `u` and `Ctrl+R` briefly highlight the text they changed. `false` turns it off. |
| `vim.g.vsneo_register_peek` | `true` | `"` in normal or visual mode shows the registers' contents. `false` turns the popup off; `"` itself still works. |
| `vim.g.vsneo_seeky_prompt_normal` | `false` | In the Seeky picker, Escape leaves the prompt for a normal mode (`j`/`k` move, `gg`/`G` jump to the ends, `i`/`a` go back to typing) and a second Escape closes. Off: one Escape closes. |

## Escape

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_esc_closes_popup` | `false` | In insert mode, with a completion list or signature help open, Escape only closes the popup and you stay in insert; a second Escape leaves insert. Off, one Escape closes the popup and leaves insert together. Signature help stays open while you type arguments, so with this on, leaving insert inside a call's parentheses takes two presses. |

## Multiple carets

Several carets are Visual Studio's own: you type once and the text lands at
every caret, IntelliSense, snippets and brace completion included. There are
three ways to get them, and all three end the same way: nvim goes to insert
mode, you type, and `<Esc>` drops the extra carets and returns to normal
mode.

| Way | How |
|---|---|
| Search matches | Search with `/` or `*`, then call `vsneo.multi_caret()` (no default key; map it, e.g. `<leader>mc`). Every match is selected, so typing replaces them; `vsneo.multi_caret('start')` / `('end')` put an empty caret before / after each instead. |
| Visual block | `<C-v>`, select the column, then `I` (insert at the block's left edge), `A` (append after its right edge; short lines are padded with spaces as in Vim, and after `$` every line's end is used) or `c` (delete the block, insert in its place). Every line gets a caret, so the typing shows on all of them as you type, not only after `<Esc>`. Lines that end left of the block's left edge are skipped by `I` and `c`, as in Vim; a line ending right at it (an empty line under a column-1 block) takes the text at its end. |
| nvim's own cursors | Neovim 0.13+ only (`:h multicursor`): `Q`, `zq{motion}`, `{Visual}Q`, `]C` / `[C`, `gQ`, `<C-l>` (clears them all; Visual Studio's Ctrl+L line cut is unbound for it). They are drawn as translucent blocks, and normal-mode commands (`dw`, `x`, `.`, `@q`) repeat at each of them inside nvim. Entering insert with cursors puts a Visual Studio caret on each, so typing lands everywhere as with the other ways; `<Esc>` puts nvim's cursors back on the last typed character. A count into insert (`3s`, `2cw`, `3A`) edits at the main cursor only, with a message: nvim runs it at the others only after `<Esc>`. On 0.13 this replaces `Q` as "replay the last macro"; use `@{register}` for that. Experimental. |
| Visual Studio's gestures | Ctrl+Alt+click, Shift+Alt+`.` (add the next match), Shift+Alt+`;` (all matches), Shift+Alt+arrows (a column of carets), Alt+drag (box). In normal or visual mode these used to collapse back to one caret; now they start the same insert session. In insert mode they always worked. |

**Whole words.** Started from a plain caret in normal mode, Shift+Alt+`.` and
Shift+Alt+`;` match the word under the caret as `*` does: `CreateDucks` does
not catch `ScenarioCreateDucks` or `CreateDucksAsync`. The first Shift+Alt+`.`
selects the word, each further press adds the next whole-word match (wrapping
at the end of the file); Shift+Alt+`;` takes all of them. With an explicit
selection - visual mode, a mouse drag - they are Visual Studio's own and match
the selected text anywhere, so a fragment can still be matched on purpose.

**Keep the word, add to it.** The matches are selected, so typing replaces
them. To add instead, move first: `Right` collapses every selection to its
end, `Left` to its start, `End` / `Home` go to each line's end / start; then
type. `Shift+Alt+;`, `Right`, `Async`, `<Esc>` turns every `CreateDucks` into
`CreateDucksAsync`. Your own insert mappings on these keys (a hard-mode
`imap <right> <esc><right>`) stand down while several carets are live - they
would leave insert and drop the carets - and apply again after `<Esc>`. A
`:Sethandler <key> i:vim` still wins. For search matches,
`vsneo.multi_caret('end')` places the carets after each match directly.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_block_carets` | `true` | Blockwise visual `I` / `A` / `c` with a caret per line. `false` keeps nvim's own block insert, which shows the text on the first line only and copies it to the others at `<Esc>`. A mapping of yours on `I`, `A` or `c` in visual mode also wins. |

`.` does not repeat a multi-caret insert (it refuses with a warning: nvim's own `.` would redo the change before it),
and a macro does not record one: the text typed at the other carets never
passes through nvim as keys. One `u` undoes the whole insert, block padding
and deletion included.

## Command output

Output longer than three lines - `:map`, `:set all`, `:ls`, `:messages` -
opens in a panel at the bottom of the editor instead of the message line.
While it is open it takes the keyboard, like Vim's more prompt:

| Key | |
|---|---|
| `j` / Down, `k` / Up | One line down or up. |
| Space, `f`, PageDown / `b`, PageUp | One page down or up. |
| `d`, `Ctrl+D` / `u`, `Ctrl+U` | Half a page down or up. |
| `g`, Home / `G`, End | Top or bottom. |
| `q`, Escape, Enter, or the close button | Close. |
| Anything else | Closes it and does its usual job, so `:` goes straight on to the next command. |

`:messages` now shows the message history here; it showed nothing before.

## Rendering

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_reduce_effects` | detect | Unset: under software rendering (Remote Desktop, a GPU-less VM, Visual Studio's hardware acceleration off) the costly parts - effects, glow, smooth scrolling, fading blinks - stand down automatically. `true`: always reduce. `false`: never. |

Everything also respects Windows' **Show animations in Windows** setting: off
means no motion at all.

## Commands

| Command | |
|---|---|
| `:Vsc <command> [args]` | Run any Visual Studio command by its name in Tools > Options > Keyboard (`:vsc` works too). Tab completes command names from the cached Visual Studio catalog, matching any part of the name and ignoring case (`:vsc joinl<Tab>` finds `Edit.JoinLines`); names that start with what you typed come first. |
| `:Vsclist [pattern]` | Open Seeky's `vscommands` picker (`:vsclist` works too), with the optional pattern already in the prompt. Rows show command names, display names and current shortcuts; fuzzy filtering covers all of them, and Enter runs the selection through `:Vsc`. The catalog refreshes whenever the picker opens. |
| `:Sethandler ...` | Choose Visual Studio or Neovim ownership for named keys by mode (`:sethandler` works too). See Key ownership below. |
| `:VSNeoToggle [on\|off]` | Toggle Vim input, or explicitly enable/disable it. Neovim and the buffer mirrors stay alive, so edits made while disabled are not lost. The clickable mode badge and rebindable `Tools.VSNeoToggle` command do the same; the setting persists in Tools > Options > VSNeo > General. |
| `:VSNeoInfo` | Show the extension, Visual Studio, Neovim and session diagnostics. The same report is under Tools > VSNeo: Diagnostics, which also works when Neovim failed to start. |
| `:Seeky [mode] [query]` | The Seeky picker. Modes: `files` (default; an empty prompt lists recent files, and `Foo.cs:42:9` opens at that line and column), `grep`, `lines` (the current file, unsaved edits included; results start at the next match below the cursor), `symbols`, `outline`, `git`, `mixed` (files and folders; `dirs` still works), `resume` (reopens the last picker as you left it: query, results, selection), and the pickers only VSNeo can feed: `buffers` (open documents, most recent first), `oldfiles` (recent files, any folder), `marks` (Enter jumps with `` ` ``), `registers` (Enter pastes with `"xp`), `diagnostics` (the Error List), `vscommands` (Visual Studio commands; Enter runs one), `keymaps` (normal mode; Enter types the keys), `command_history` and `search_history` (Enter runs it again), `quickfix` (nvim's current quickfix list, for example one exported with `Ctrl+Q`; Enter jumps to the entry as `:cc` does, so `:cnext` carries on from it) and `breakpoints` (every breakpoint on a file line; disabled ones are marked). From visual mode (`:'<,'>Seeky grep`) with no query, greps the selection. Settings (font, opacity, background blur) live in `%LOCALAPPDATA%\SeekyVS\settings.json`. |
| `:VSNeoDnd [on\|off]` | Do not disturb; see above. |
| `:VSNeoPreset [name\|none]` | Switch the preset live; no argument lists them. See Presets. |
| `:e <file>` | Opens the file in Visual Studio (`:Edit`). `:e .` opens Solution Explorer. |
| `:b <name>` | Switches to an open document (`:Buffer`). |
| `:bn` / `:bp` | Next / previous tab (`:Bnext` / `:Bprevious`). |
| `:w` | Save the document (`File.SaveSelectedItems`; `:Write`). `:w foo` saves the document under its own name and warns that `foo` was ignored: Visual Studio has no write-to-another-name (Save As is a dialog). A ranged `:'<,'>w` does nothing. |
| `:q`, `:quit`, `:wq`, `:x`, `:xit` | Close the document (`:Quit`); `:wq`, `:x` and `:xit` save first (`:Xit`). `:qa` / `:qall` exits Visual Studio (`:Qall`). The bang is accepted but cannot discard: Visual Studio has no close-without-saving command, so `:q!` / `:wq!` close like `:q`, and Visual Studio asks about unsaved changes. These, `:e` and the undo commands also work after a `\|` (`:w \| q`). |
| `:undo`, `:redo`, `:earlier`, `:later` | One Visual Studio undo / redo step (`:Undo` / `:Redo`); nvim's undo tree is never used. A count or time (`:undo 3`, `:earlier 10m`) cannot be honored: it is ignored with a warning. |
| `:sp` / `:vsp` | Split / new vertical tab group. |
| `:Explore`, `:Ex`, `:Sexplore`, `:Vexplore`, `:Hexplore`, `:Texplore` | Solution Explorer, synced to the current document (netrw's directory buffers cannot be shown). |

### Solution Explorer navigation

**Tools > Options > VSNeo > Solution Explorer > Vim navigation** enables
Vim keys in Solution Explorer. It is off by default. With it enabled, `j`/`k`
move, `gg`/`G` jump to the first/last visible item, `h`/`l` collapse/expand,
`o` or Enter opens the item, and `q` returns to the active document. The keys
apply only while Solution Explorer is active; its search box and inline text
editing keep normal Visual Studio input.

### Key ownership

`:Sethandler` follows IdeaVim's syntax. Give it one named key and one or more
mode/owner assignments:

```vim
:Sethandler <C-p> n:ide i:ide
:Sethandler <Esc> n:vim i:vim
:Sethandler <F2> a:ide c:vim
```

`ide` passes the key to Visual Studio. `vim` sends it to Neovim, including a
named Insert-mode key that has no mapping and Enter in Normal mode. Without a
rule, VSNeo's existing ownership is unchanged. Later definitions override
earlier ones; a key-specific rule wins over a mode default. Omit the key to set
a default for the shortcuts in that mode - Ctrl and Alt chords and the function
keys, as in IdeaVim. A default never covers typed text, Escape or the editing
keys (`<BS>`, `<CR>`, `<Tab>`, arrows); name one of those to route it:

```vim
:Sethandler a:ide c:vim
```

Modes: `n` Normal, `i` Insert, `x` Visual, `s` Select, `v` Visual and Select,
`c` Command-line, `r` Replace, `o` Operator-pending, `a` all. Join modes with
`-` as in IdeaVim: `n-v` is Normal and Visual, `n-i-x` adds Insert (a list,
not a range). Rules are read from a local immutable
snapshot on the key path and take effect immediately; put them in your config
to restore them at startup.

An insert mapping on a named key (`imap <Left> <Esc>`) claims that key without
a rule. The typing keys - `<CR>`, `<BS>`, `<Tab>`, `<S-Tab>`, `<Del>` - and
the ones completion plugins map besides them - `<C-Space>`, `<Up>`, `<Down>`,
`<C-e>`, `<C-y>`, `<C-f>`, `<C-b>`, `<C-k>` - are claimed only from a global
mapping your config's own files made (the init file, its `lua/` and
`plugin/`, a lazy.nvim spec's `config` function, the rc pair; re-sourcing one
counts), or one present at a `:lua vsneo.keymaps_refresh()`. Pairing and
completion plugins map exactly these, and Enter and Tab would stop reaching
IntelliSense: what a plugin's `setup()` maps, or lazy.nvim's `keys` on its
behalf, is not claimed. `:Sethandler <CR> i:vim` claims one regardless.

VSNeo unbinds Ctrl+E, D, U, B, Y, R, W, O, I, N, P and L from Visual Studio at
every startup so Vim can have them, and a binding you add back in Tools >
Options > Keyboard is removed again at the next one. An `ide` rule for one of
those keys therefore reaches a Visual Studio with nothing bound to it and does
nothing.

The architecture's safeguards still win: printable Insert-mode text stays with
Visual Studio; Ctrl+Alt(+Shift), Shift+Alt and AltGr chords are never claimed;
non-document views and VS-owned foreign focus are left alone; `u` and
Normal-mode Ctrl+R remain Visual Studio undo/redo. An explicit `vim` rule for a
named Insert key overrides the IntelliSense popup gate for that key.

Disabling VSNeo is separate from `:VSNeoDnd`: DND suppresses only visual
effects, while `:VSNeoToggle` suspends Vim input and Vim-owned popups. Background
synchronization continues, and re-enabling uses the same running Neovim.
Disabled, the caret and selection are plain Visual Studio's (nvim's cursor is
neither followed nor fed), completion lists stay open, and the Ctrl chords
above get their Visual Studio bindings back (Ctrl+N new file, Ctrl+Y redo, the
Ctrl+R refactor chords, Ctrl+L line cut); enabling takes them again. VSNeo records each binding
it takes in `%LOCALAPPDATA%\VSNeo\unbound-keys.txt` and restores from that, so
a binding an older version took before the record existed stays gone - Tools >
Options > Keyboard > Reset brings those back. On re-enable, nvim's cursor
moves to wherever Visual Studio's caret is.

### Seeky chords

Visual Studio key bindings, so they work in every mode (insert included)
and leave nvim's keys alone. Rebind them in Tools > Options > Keyboard
(`Tools.Seeky*`), or reach them from nvim by name:
`vsneo.cmd('Tools.SeekyFindFiles')`.

| Keys | Command | Picker |
|---|---|---|
| `Ctrl+Shift+Alt+O` | `Tools.SeekyFindFiles` | Files |
| `Ctrl+Shift+Alt+I` | `Tools.SeekyLiveGrep` | Live grep |
| `Ctrl+Shift+Alt+G` | `Tools.SeekyGrepWord` | Grep the selection, else the word under the cursor |
| `Ctrl+Shift+Alt+L` | `Tools.SeekyCurrentFile` | Search the current file |
| `Ctrl+Shift+Alt+,` | `Tools.SeekySymbols` | Workspace symbols |
| `Ctrl+Shift+Alt+B` | `Tools.SeekyDocumentOutline` | Document outline |
| `Ctrl+Shift+Alt+M` | `Tools.SeekyGitModified` | Git modified files |
| `Ctrl+Shift+Alt+R` | `Tools.SeekyResume` | Reopen the last picker as you left it |

Inside the picker:

| Keys | Action |
|---|---|
| `F1`, `Ctrl+/` | Every key and picker, in the picker itself (`?` in prompt normal mode) |
| `Tab`, `Ctrl+G` | Next mode: Files, Grep, Current File, Symbols, Git, Files & Folders |
| `Ctrl+R` | Match mode. Grep: plain, regex, fuzzy, any (`a\|b` matches either literal). Find Files: fuzzy, plain (a literal piece of the path, smart case), glob (`**/*Test*.cs`). The prompt shows which; both are saved per solution |
| `Ctrl+D` | Grep rows: definitions only. Live Grep searches again and lists up to 100 definitions from the whole workspace; Current File filters the rows it has |
| `Ctrl+F` | Grep inside the selected file or folder |
| `Enter` / `Ctrl+V` / `Ctrl+X` | Open the pick / in a new vertical tab group (`:vsp`) / in a split (`:sp`). Picks land in normal mode. `Ctrl+V` takes the paste chord; `Shift+Insert` still pastes |
| `Ctrl+Space` | Mark the selected row for quickfix or bookmark export. Marked rows show `+`; toggling moves to the next result. With no marked rows, quickfix exports every listed result and bookmarks take the selected row |
| `Ctrl+B` | Add Visual Studio bookmarks at the marked rows (or the selected one). The picker stays open and says what was added; see [Bookmarks](#bookmarks) |
| `Ctrl+Q` | Replace nvim's quickfix list with the marked rows (or all listed results), close, and jump to the first; walk the rest with `:cnext` / `:cprev` (nvim's `]q` / `[q`) |
| `Ctrl+Shift+Q` | Export into a new quickfix list instead, preserving the current list in quickfix history |
| `Alt+Q` | Append to the current quickfix list and close without moving the editor |
| `Ctrl+T` | Next colour theme (saved globally). `nvim` takes your colorscheme's colors: Telescope's groups (`TelescopeNormal`, `TelescopeSelection`, `TelescopeMatching`, …) where defined, else `NormalFloat`, `FloatBorder`, `Visual`, `Search` |
| `Ctrl+±` / `Ctrl+0` | Font size |
| `Ctrl+Shift+±` / `Ctrl+Shift+0` | Window size |
| `↑` on an empty prompt | Past queries |

### Quickfix workflows

Marks belong to the current result set and reset when new results arrive -
`Ctrl+D` in Live Grep included, since it searches again. The current
definitions-only filter applies to both marked and unmarked exports.

After a replace or new-list export, `:cnext` / `:cprev` (or `]q` / `[q`)
walks the entries and `:clist` displays them in VSNeo's command-output panel.
After Ctrl+Shift+Q, use `:colder` and `:cnewer` to move between quickfix lists.
Alt+Q is the collecting workflow: export one search, search for something else,
then append more locations without losing the first set or moving the editor.

Refine an exported list without running another search:

```vim
:Cfilter Important    " keep only entries whose text matches Important
:Cfilter! Test        " remove entries whose text matches Test
```

For batch edits, `:cdo {cmd}` runs a command at every quickfix entry and
`:cfdo {cmd}` runs one in every file in the list. For example:

```vim
:cfdo %s/OldName/NewName/ge
```

### Bookmarks

Quickfix is for triage: a list you walk once and replace with the next search.
`Ctrl+B` is for locations you want to keep. It adds ordinary Visual Studio
bookmarks, the ones `Edit.ToggleBookmark` makes: they show in the margin and in
View > Bookmark Window, are walked with `Edit.NextBookmark` /
`Edit.PreviousBookmark`, and are saved with the solution.

- Mark rows with `Ctrl+Space`, then `Ctrl+B`. With nothing marked, the selected
  row is bookmarked. Unlike quickfix, it never takes every listed result.
- One export adds at most 25 bookmarks; the status line says how many were left
  out. A line that already has a bookmark is skipped, so repeating an export
  adds nothing twice.
- Files that are not open are bookmarked without being opened.
- It does not need nvim, and it does not touch the quickfix list.

Review and narrow the list before batch edits, preferably on a clean
source-control tree. Every matching file is switched through Visual Studio;
changes remain ordinary Visual Studio edits and are not saved automatically.
Start with `:cdo` on a small list before using `:cfdo` across a solution.

### Seeky appearance

Appearance settings live in `%LOCALAPPDATA%\SeekyVS\settings.json` and are
re-read every time the picker opens:

```json
{
  "fontFamily": "mono",
  "opacity": 100,
  "blurBackground": true
}
```

Set `"blurBackground": true` to blur the whole Visual Studio window behind
the picker, including the area around it, while keeping the picker's text
sharp. The picker background stays slightly tinted with the active theme for
readability. Clicking the blurred area outside the picker closes it. The
setting is `false` by default; remove it or set it to `false` for the original
opaque background. `opacity` is a separate whole-picker setting from 30 to
100, and also affects the text.

In mappings, run commands with `<Cmd>`, not `:`:

```vim
nnoremap <leader>b <Cmd>Vsc Build.BuildSolution<CR>
nnoremap <Esc> <Cmd>nohlsearch<CR>
xnoremap <leader>cc <Cmd>Vsc Edit.CommentSelection<CR>
```

A `:` mapping really opens the command line, so every press switches the mode
to command-line and back: the mode badge redraws, mode-change cursor effects
(`glitch`, `flicker`) fire, and the command-line popup can flash. `<Cmd>` runs
the command without a mode change. In visual mode it also keeps the selection
Visual Studio acts on; `:` would insert `'<,'>`, and `:Vsc` takes no range, so
a visual `:Vsc` mapping fails with E481. Keep `:` only where the range is the
point (`:s` or `:m` over a selection) or the command line should stay open.

From Lua, in mappings:

| Function | |
|---|---|
| `vsneo.cmd(name, args)` | Run a Visual Studio command. |
| `vsneo.goto_cmd(name, args)` | The same, recording a jump first so `''` comes back. |
| `vsneo.seeky(mode, query)` | Open the Seeky picker (modes as `:Seeky`), recording a jump first. Grep and symbol picks land on the match; others on the first non-blank. |
| `vsneo.multi_edit()` | Arm a multi-edit: the next change (`cw`, `ciw`, ...) is replayed at every match of the last search. |
| `vsneo.multi_caret(where)` | Put a Visual Studio caret on every match of the last search and enter insert mode: typing lands at all of them at once, IntelliSense included; `<Esc>` drops the extra carets. Matches are selected (typing replaces them); `'start'` / `'end'` put an empty caret before / after each instead. `\zs`/`\ze` narrow the match as in `/`. Up to 1000 matches, single-line; `.` and macros do not repeat it. See [Multiple carets](#multiple-carets). |
| `vsneo.jump()` | The flash-style labeled jump to any visible match: type characters, then the label. On `s` with `vim.g.vsneo_s_jump = 'flash'`, or bind it to a key of your own. |
| `vsneo.jump_words()` | The word jump (EasyMotion / PeasyMotion-style): every word start in the visible window is labeled at once, one key for the nearest and two for the rest. On `s` with `vim.g.vsneo_s_jump = 'words'`, or bind it to a key of your own. |
| `vsneo.cmd_select(name)` | Run a command that changes the selection, then take that selection into nvim's visual mode: `Edit.ExpandSelection`, `Edit.SelectCurrentWord`, `Edit.SelectToDefinition`... |
| `vsneo.operator(name)` | A Visual Studio command as a Vim operator. Returns the rhs for an `expr` mapping: `vim.keymap.set({ 'n', 'x' }, 'gs', vsneo.operator('Edit.SortLines'), { expr = true })`, then `gsap`, `gs3j`, visual `gs`. The range is selected in the editor, the command runs over it, and the selection collapses to its start. A blockwise visual selection (`<C-v>`) is passed as the plain range from its first to its last position, so the command acts on the whole lines in between, not on the block. |
| `vsneo.keymaps_refresh()` | Resend the mapping tables the which-key popup reads, after defining mappings on the command line. |

```lua
vim.keymap.set('n', '<leader>b', function() vsneo.cmd('Build.BuildSolution') end, { desc = 'Build' })
```

## Default mappings

Rebind any of these in your rc.

| Keys | Runs |
|---|---|
| `gd` / `gD` / `gi` / `gr` | Go to definition / declaration / implementation, find all references |
| `[d` / `]d` | Previous / next error |
| `K` | Quick info |
| `<leader>rn` | Rename (only if your rc leaves the keys unmapped; your `mapleader` applies) |
| `<leader>ca` | Quick actions (same) |
| `<leader>sf` / `sg` / `sw` / `s/` | Seeky: files / live grep / grep the word under the cursor / search the current file (only where no mapping of yours overlaps the keys) |
| `<leader>ss` / `so` / `sm` / `sr` | Seeky: workspace symbols / document outline / git modified / resume (same) |
| `<leader>sb` / `s.` / `s'` / `s"` | Seeky: open documents / recent files / marks / registers (same) |
| `<leader>sd` / `sk` / `s:` / `s?` | Seeky: diagnostics / keymaps / command history / search history (same) |
| `<leader>sq` / `sB` | Seeky: the quickfix list / breakpoints (same) |
| `<leader>f` | Format document (same) |
| `.` | Repeat the last change, including one that went through insert mode (VSNeo reconstructs the typed text; see the design notes) |
| `ar` / `ir` | A region / inner region: the innermost outlining region around the cursor (a method, class, namespace, block, `#region`, whatever the language service folds), linewise. `ir` leaves out the header and closing line. A count picks an outer one: `v2ar`, `d2ar`. |
| `]r` / `[r`, `]R` / `[R` | Next / previous region start, next / previous region end. Counts work, `''` comes back, and under an operator they take whole lines: `d]r`. |
| visual `+` / `-` | Expand the selection to the enclosing syntax node / shrink it back (`Edit.ExpandSelection` / `Edit.ContractSelection`, the language service's semantic selection, like nvim-treesitter's incremental selection). The new selection becomes nvim's visual selection. Only if your rc leaves them unmapped in visual mode. |
| `gc{motion}`, `gcc`, visual `gc` | Comment or uncomment with Visual Studio (`Edit.CommentSelection`) as a real operator: `gcap`, `gc3j`, `gcc`. Counts and `.` work. Only if your rc leaves `gc` unmapped. |
| `={motion}`, `==`, visual `=` | Format with the language service (`Edit.FormatSelection`) instead of nvim's `'indentexpr'`, which is not Roslyn's formatter: `=i{`, `==`, `=G`. Only if your rc leaves `=` unmapped. |
| visual-block `I` / `A` / `c` | Insert / append / change with a Visual Studio caret on every line of the block, typing shown on all of them live ([Multiple carets](#multiple-carets)). Charwise and linewise visual keep Vim's own keys. Only if your rc leaves the keys unmapped in visual mode; `vim.g.vsneo_block_carets = false` turns it off. |
| `<C-o>` / `<C-i>` (and `<Tab>`) | Visual Studio's navigate backward / forward. The landing line is centered, as are `gd`, `gD`, `gi`, `[d` and `]d` (and `:Vsc` of the same commands) |
| `zf` | Create a fold (a real Visual Studio outlining region) |
| `u` / `<C-r>` | Visual Studio's undo / redo (nvim's undo tree is not used). A change through insert mode undoes and redoes as one step, as in Vim: `c3wXYZ<Esc>` then `u` restores the three words. Ctrl+Z inside insert mode stays Visual Studio's own word-sized step. |
| `<C-w>` family, `:split`, `:vsplit` | Visual Studio's tab groups and splits |
| `<C-n>` / `<C-p>` in insert | Next / previous item in an open completion list; with none open, opens one (`Edit.CompleteWord`). Visual Studio's own Ctrl+N (new file) and Ctrl+P are unbound for this. An `imap <C-n>` of yours wins while no popup is open (with one open, insert mappings never run, so the list walk wins); `:Sethandler <C-n> i:vim` wins always. |
| `<C-6>` / `<C-^>` | Alternate document, repeated presses walk further back |
| `gb` | Labeled jump to any open tab |
| `"` | Register peek popup (`vim.g.vsneo_register_peek = false` turns it off) |
| `s` | Vim's own (`cl`) by default. With `vim.g.vsneo_s_jump` set (see Jump labels): a labeled jump. `'flash'`: type characters, then the label; the text being searched is dimmed while labels are up. `'words'`: every word start in the window gets a label at once, with nothing to type first and no dimming; the nearest words take one key, the rest two (a prefix, after which only its words stay labeled), and any key that is no label cancels. Labels are the 26 lowercase letters, then the uppercase ones, then two keys (`;a` ... `;z`): 78 in all, nearest matches first. While a macro records or runs, labels stand down and `s` is Vim's own (`cl`), so the register replays |
| `f` / `F` / `t` / `T` | As in Vim; with several matches on the line, labels pick one. No labels while a macro records or runs, so a recorded `fx` replays as Vim's `fx`. With `vim.g.vsneo_jump_char_window = true` (off by default) they work as flash.nvim's char mode with `jump_labels`: across the lines of the visible window in the motion's direction, the cursor goes to the first match at once and the further ones get labels. Any key that is not a label runs as itself, and `h` `j` `k` `l` `i` `a` `r` `d` `c` are never labels, so `fpj` or `fpi` need no Escape. Case follows `'ignorecase'`/`'smartcase'`, `t`/`T` stop one character short (a match with no character on that side of its line is passed over), and `;`/`,` continue from the landing as native repeats, which match the typed case only (with more than 41 further matches `;` starts a two-key label instead). The motion's own key repeats too, as in flash: after `fp`, `f` goes to the next match and `F` to the previous, across lines and past the window, until another key is typed or the cursor moves some other way. Counts, macros and operators (`dfx`) stay Vim's own |
| `ZZ` / `ZQ` | Close the document |
| `ZR` | Refused with a message (Neovim 0.13's restart would end the session Visual Studio is using); Tools > VSNeo: Restart Neovim is the restart. `:restart`, `:detach` and `:connect` are refused the same way, in every abbreviation (`:rest`, `:det`, `:conn`), through `:VSNeoNotHere`. Not caught, like `:q`: one run from another command (`:silent restart`, `:execute 'restart'`) |
| `q:` / `q/` / `q?` | Open the command line (`:`, `/`, `?`), where `<Up>` walks the history. The command-line window itself is an nvim window Visual Studio cannot show, so `<C-f>` on the command line does nothing (`'cedit'` is forced empty) |
| `p` / `P` | As in Vim; on Neovim 0.13 and later the text put is flashed like a yank (a block put flashes the block) |
| `g-` / `g+` | Visual Studio's undo / redo, one step (only if your rc leaves the keys unmapped) |
| `U` | Visual Studio's undo, one step: there is no line undo (same) |
| `af` / `if` | A function / inner function, from Roslyn's syntax tree: the innermost method, constructor, operator, local function, accessor or lambda around the cursor. `af` includes the doc comment and is linewise when the declaration owns its lines; `if` is the body between the braces, or the expression of an `=>` body. A count goes outward: `d2af`. In C# from Roslyn; in C++ (and anything else with a Visual Studio code model) from that code model; elsewhere from nvim's treesitter when it has a parser for the language (C ships with nvim), else Visual Studio's outlining regions (the innermost one, for `af` and `ac` alike). |
| `ac` / `ic` | A class / inner class (any type: class, struct, interface, record, enum), the same way. |
| `]m` / `[m`, `]M` / `[M` | Next / previous method start, next / previous method end (`}` or `;`), lambdas and accessors skipped. Counts work, `''` comes back, and under an operator they take whole lines. Without a C# tree they use Visual Studio's code model (C++), then treesitter, and with no parser either they are nvim's own keys, as before. |
| `]]` / `[[` | Next / previous type. |
| `%` on `#region` / `#if` | Jumps to `#endregion`, and through `#elif`, `#else`, `#endif` and back to `#if` - nvim's own matchit with the C# and C ftplugins. |

## Options VSNeo sets for you

These are forced after your rc, and again after every `:source`, because the
editor sync depends on them; setting them yourself has no lasting effect:
`wrap=false`, `sidescrolloff=0`, `splitkeep` (`topline`, or `cursor` for a
resize that would cover the cursor), `laststatus=0` (also against a live
`:set`: each row it takes is a row nvim's window lacks next to Visual
Studio's view),
`swapfile=false`, `backup=false`, `writebackup=false`, `shortmess+=A`,
`foldmethod=manual`, `foldlevel=99`, `inccommand=''`, `cedit=''` (no key
opens the command-line window), and
`g:snacks_scroll=false` / `g:minianimate_disable=true` (scroll animation
plugins move nvim's own window step by step; Visual Studio animates scrolls
itself, see `vsneo_scroll_animation_length`; snacks' scroll module is also
disabled once loaded, so a custom `scroll.filter` cannot bring it back).
`filetype plugin
indent on` is set, and `clipboard=unnamedplus` when a clipboard is
available, so yanks and Visual Studio's clipboard are one. `:w` is routed
to Visual Studio's save (a `BufWriteCmd`), so nvim never writes the file.

Scroll plugins that remap `<C-d>`, `<C-u>`, `<C-e>` or `zz` and step the
window on a timer - neoscroll.nvim, cinnamon.nvim, vim-smoothie - have no
switch to force off, and fight the view the same way: `<C-d>` moves the
cursor half a page while the view moves a line or two. Keep them out of
VSNeo with `cond = not vim.g.vsneo` in their plugin spec (lazy.nvim), or
an `if not vim.g.vsneo` around their setup.

Messages and showcmd appear in Visual Studio's status bar, right of the mode
badge; a message of several lines is joined onto that row (hover it for the
lines). `cmdheight` sets how long a message may be before it opens the pager
instead: more than three lines, or more than `cmdheight` if that is larger.
nvim's own `cmdheight` stays 0, so `:set cmdheight?` reports 0: rows it took
would be rows its window lacks next to Visual Studio's view, and `L`, `<C-d>`
and scrolling would land that many lines off.

A document in a floating window shows its messages in its own bottom-right
corner instead (the status bar may be on another monitor); showcmd stays in
the status bar.

`laststatus` is read the same way. `set laststatus=2` draws a statusline
under each view, rendered by nvim from your `'statusline'` (a `%`-format,
lualine, heirline: anything that sets the option), in its highlight
colors. Left at nvim's default, VSNeo's own line shows the mode, the file,
`[+]`, `line:col` and the position. The mode chip is available to your own
line as `%{%v:lua.vsneo.statusline_mode()%}`, colored by the
`VSNeoStatusMode{Normal,Insert,Visual,Replace,Command,Pending,Terminal}`
groups (defaults; override them in the rc). The line always describes the
focused view; other views keep their last line, dimmed. `%m` follows
Visual Studio's unsaved state, so its save clears it. Click handlers
(`%@`) do not work. A `%{}` that fails is reported once as a warning, not
on every key, and leaves `v:errmsg` alone. `laststatus=3` (one
global line) is not drawn yet. How to write a statusline, with examples:
[`statusline.md`](statusline.md).

Vertical `scrolloff` is supported, including live `:set scrolloff=...` changes.
Visual Studio applies the padding using its laid-out lines, so folded regions
and CodeLens are accounted for. When you scroll the view yourself (wheel,
scrollbar) in normal mode, the window stays where you put it and the cursor
moves out of the padding, as `<C-e>` does in Vim. Horizontal `sidescrolloff`
remains forced to zero.

Syntax highlighting and Treesitter are off by default, since Visual Studio
draws the text and nvim's highlighting is never seen. Unlike the list above,
this one can be undone: set `vim.g.vsneo_syntax = 1` (or `true`) and run
`syntax on` in your rc if an indent script or plugin needs syntax information.

## Environment variables

A Tools > Options value always wins over its variable; the full order is under
[Startup, restart and diagnostics](#startup-restart-and-diagnostics).

| Variable | |
|---|---|
| `VSNEO_NVIM_PATH` | Full path to `nvim.exe`, or the folder it is in, when Tools > Options > VSNeo > Neovim path is empty and it is not on `PATH`. |
| `VSNEO_CONFIG` | The Neovim config directory when Tools > Options > VSNeo > Config directory is empty. Default `%LOCALAPPDATA%\vsneo`. |
| `VSNEO_TRACE_KEYS` | `1` logs every key decision to `%TEMP%\vsneo.log` (diagnostics). |
| `VSNEO_TRACE_STALLS` | `1`, Debug builds only: logs what the UI thread was running when it failed to answer within 50 ms (`ui stall sample:`). Suspends that thread to read its stack, which can hang Visual Studio; set it for one diagnostic run, not for daily use. |

## Presets

A preset is a whole look under one name: cursor colors and shape, blinking,
glow, trail, effects and mode line.

| Option | Default | |
|---|---|---|
| `vim.g.vsneo_preset` | none | A name from the table below (`'blade_runner'`, `'tokyo_night'`, `'catppuccin_mocha'`, ...). Case, spaces and dashes don't matter. |

`:VSNeoPreset <name>` switches live for the session; Tab completes the names.
`:VSNeoPreset none` goes back to your rc's look, and `:VSNeoPreset` alone
lists them with the active one marked. To keep one across restarts, set
`vim.g.vsneo_preset` in your rc.

| Preset | Look | Effects |
|---|---|---|
| `blade_runner` | orange / teal / magenta, expand blink | scanline, torpedo, flicker, sparks |
| `matrix` | phosphor green, red-pill replace, blue-pill visual, phase blink | matrix, sparks, flicker |
| `cyberpunk2077` | Night City yellow / netrunner cyan / Arasaka red, hard blink | glitch, circuit, scanline, sparks |
| `tokyo_night` | Tokyo Night: blue / green / red / purple / orange, smooth blink, soft glow | pixiedust |
| `tokyo_night_light` | Tokyo Night Light's ink tones, no glow | ripple |
| `catppuccin_mocha` | Catppuccin Mocha: lavender / green / red / mauve / peach, smooth blink, soft glow | ripple, pixiedust |
| `catppuccin_macchiato` | Catppuccin Macchiato, same roles | ripple, pixiedust |
| `catppuccin_frappe` | Catppuccin Frappé, same roles | ripple, pixiedust |
| `catppuccin_latte` | Catppuccin Latte (light), no glow | ripple |
| `neovide` | Neovide's defaults: 0.15 s trail at full size, Visual Studio's caret and colors | none |

**Who wins depends on how the preset was picked:**
- **`:VSNeoPreset <name>`** wins over your rc for the session, so trying a
  look needs no rc edit. The whole look is the preset's: colors, cursor
  shape, blinking, glow, trail, effects and mode line, and a look setting the
  preset leaves out is the default rather than your rc's value. Settings
  outside the look (beacon size, smooth-scroll lengths, ...) stay yours.
  `:VSNeoPreset none`, or `:source` of your rc, brings the rc's look back.
- **`vim.g.vsneo_preset` in the rc** is a base: it fills in only what your rc
  doesn't set, so the rc can tweak a preset (`vsneo_cursor_glow = false` over
  Blade Runner, say).

Either way a preset is never written into your `vim.g` variables, so
switching leaves nothing behind. Do not disturb still turns everything off
over a preset.

The film presets' values are in [`examples/vsneorc.lua`](../examples/vsneorc.lua) as
commented blocks, to copy and adjust; the theme presets are in the `PRESETS`
table of `VSNeo_Extension/Lua/vsneo.lua`.
