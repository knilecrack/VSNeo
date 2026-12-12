using System;
using System.Collections.Generic;
using System.Threading;
using Microsoft.VisualStudio.Shell;
using Microsoft.VisualStudio.Text;
using Microsoft.VisualStudio.Text.Editor;
using Microsoft.VisualStudio.Text.Editor.OptionsExtensionMethods;
using VSNeo_Extension.Infrastructure;
using VSNeo_Extension.Nvim;

namespace VSNeo_Extension.Editor;

// Multi-caret insert sessions: several Visual Studio carets for the length of
// one insert session. Insert typing is Visual Studio's, so it lands at every
// caret natively, IntelliSense included. Three ways in, one session:
//   - nvim asks (vsneo_multi_carets): the matches of @/ (vsneo.multi_caret)
//     or the lines of a visual block (I / A / c) - placed here once the mode
//     cache reads Insert;
//   - Visual Studio made them (Ctrl+Alt+click, Shift+Alt+. / ; ,
//     Shift+Alt+arrows) in normal or visual mode, where typed keys are
//     nvim's commands - nvim is asked into insert (vsneo.vs_carets) and the
//     carets are kept until it gets there.
// While the session lasts the caret passes leave the view alone (nvim has one
// cursor; applying it, or resetting the selection, would collapse the rest).
// Leaving insert ends it, and the ordinary ResetSelection drops the extras.
internal sealed partial class CursorSynchronizer
{
    // UI thread only. A request from nvim waits here until the mode cache
    // reads Insert: the notification and the mode push are separate
    // messages, and selections placed in normal mode are cleared by the next
    // cursor report.
    private int[]? _multiCaretPending;   // {row, startByte, endByte, pad} per caret
    private int _multiCaretPrimary;
    private string? _multiCaretPath;     // the buffer nvim placed them in; another view's text is not theirs
    private int _multiCaretDeadline;     // TickCount; a request whose insert never came is dropped
    private int _multiCaretValidThrough; // the hub's ModeSequence the request belongs to, at most
    private int _multiCaretLiveSequence; // the ModeSequence of the insert a live session runs in

    // Typed text held while carets nvim is about to ask for are not placed yet
    // (see TryHoldTyping). UI thread only.
    private string _heldText = string.Empty;
    private IWpfTextView? _heldView;     // the view the held text was typed in, never another
    private System.Windows.Threading.DispatcherTimer? _heldFlush;
    private bool _heldForStart;          // held for a gesture's carets: no timer, typed once they are live

    // Visual Studio made the carets and nvim was asked into insert: they are
    // held until it arrives, or until the deadline if it never does.
    private bool _multiCaretStarting;
    private int _multiCaretStartDeadline;
    private int _multiCaretStartSequence; // the ModeSequence the gesture was made at

    private bool _multiCaretLive;        // in insert with the carets: they are the typist's
    private bool _placingMultiCarets;    // our own broker calls, not a user gesture
    private string? _caretWord;          // the word Shift+Alt+. / ; started from, whole-word matched
    private bool _caretCommand;          // an add-a-caret command is running...
    private int _caretCommandUntil;      // ...until this TickCount

    private const int MultiCaretArmMs = 1000;
    private const int HeldTypingMs = 250;

    /// <summary>
    /// UI thread. Raised around edits Visual Studio's selections move under
    /// without the user touching them - the mirror's drain of nvim's edits,
    /// u and &lt;C-r&gt; - so a selection change inside reads as no gesture.
    /// </summary>
    internal static int TextDrivenDepth;

    /// <summary>
    /// UI thread. Text-driven from now until the dispatcher is idle: an
    /// undo's restored carets are reported by the broker after the undo
    /// returns (seen in the log: vs_carets 30 ms after Exec VSStd97.Undo).
    /// </summary>
    internal static void HoldTextDrivenUntilIdle(IWpfTextView view)
    {
        TextDrivenDepth++;
#pragma warning disable VSTHRD001, VSTHRD110
        view.VisualElement.Dispatcher.BeginInvoke(
            System.Windows.Threading.DispatcherPriority.ContextIdle,
            new Action(() => TextDrivenDepth--));
#pragma warning restore VSTHRD001, VSTHRD110
    }

    /// <summary>View property: the per-line selections of a ragged $ block are drawn.</summary>
    internal static readonly object RaggedBlockKey = new object();

    /// <summary>
    /// UI thread. The gesture start, expired at its deadline wherever it is
    /// read: when nvim declines vs_carets nothing reports back, no caret
    /// pass runs, and a flag left set kept every click from reaching nvim.
    /// </summary>
    private bool StillStarting()
    {
        if (_multiCaretStarting && PastDeadline(_multiCaretStartDeadline))
        {
            _multiCaretStarting = false;
            DropGestureTyping();
        }

        return _multiCaretStarting;
    }

    private static bool PastDeadline(int deadline)
    {
        var state = VSNeo_ExtensionPackage.Session?.State;
        return MultiCaretDecision.Expired(
            Environment.TickCount, deadline, state?.Mode ?? VimMode.Unknown, state?.ModeTick ?? 0);
    }

    /// <summary>
    /// UI thread, the key paths. A field read: the user's insert mappings
    /// stand down while several carets are live (InsertKeyDecision), so the
    /// arrows, Home and End move all of them.
    /// </summary>
    internal bool MultiCaretSessionActive => _multiCaretLive || StillStarting();
    private const int Stride = 4;

    /// <summary>
    /// UI thread, the command filter's Exec, before Visual Studio runs an
    /// add-a-caret command (CaretCommands). With no selection its first run
    /// selects the word under the caret - a single selection - which is
    /// then a session too. A field write: the filter is the key path.
    /// </summary>
    internal void ExpectCaretCommand()
    {
        _caretCommand = true;
        _caretCommandUntil = unchecked(Environment.TickCount + 500);
    }

    /// <summary>
    /// UI thread, the command filter's Exec, after Visual Studio ran an
    /// add-a-caret command. Nothing selected means nothing to expect; a
    /// selection keeps the expectation until its deadline, in case the
    /// broker reports it late. Outside normal and visual mode no session
    /// starts from it, so nothing is expected either.
    /// </summary>
    internal void CaretCommandDone(IWpfTextView view)
    {
        var mode = VSNeo_ExtensionPackage.Session?.State.Mode;
        if ((mode != VimMode.Normal && mode != VimMode.Visual)
            || (view.Selection.IsEmpty && (view as ITextView2)?.MultiSelectionBroker?.HasMultipleSelections != true))
        {
            _caretCommand = false;
        }
    }

    /// <summary>UI thread. Carets from vsneo_multi_carets, placed now or on the entry into insert.</summary>
    internal void ArmMultiCarets(int primary, int[] flat, int validThrough, string? path)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        using var perf = Perf.Time("CursorSynchronizer.ArmMultiCarets");

        _multiCaretPending = flat;
        _multiCaretPath = string.IsNullOrEmpty(path) ? null : path;
        _multiCaretPrimary = primary;
        _multiCaretValidThrough = validThrough;
        _multiCaretDeadline = unchecked(Environment.TickCount + MultiCaretArmMs);

        var view = _activeView;
        if (view != null && !view.IsClosed && VSNeoSettings.Enabled)
        {
            HoldForMultiCarets(view, VSNeo_ExtensionPackage.Session?.State.Mode ?? VimMode.Unknown);
        }
    }

    /// <summary>
    /// UI thread, from every caret pass. True while a multi-caret session
    /// owns the view's caret and selections: the pass must not apply nvim's
    /// cursor (one caret) or reset the selection (which clears the rest).
    /// </summary>
    private bool HoldForMultiCarets(IWpfTextView view, VimMode mode)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        int sequence = VSNeo_ExtensionPackage.Session?.State.ModeSequence ?? 0;
        if (_multiCaretPending != null
            && (PastDeadline(_multiCaretDeadline) || sequence > _multiCaretValidThrough))
        {
            // Its insert never came, or came and went before this pass: the
            // next insert is someone else's.
            _multiCaretPending = null;
        }

        // A live session ends with its own insert. The mode cache alone can
        // miss that: Esc and the next o reach the hub before this pass runs,
        // and both passes read Insert. The sequence moved, so the carets go.
        if (_multiCaretLive && sequence != _multiCaretLiveSequence)
        {
            _multiCaretLive = false;
            _caretWord = null;
            (view as ITextView2)?.MultiSelectionBroker?.ClearSecondarySelections();
        }

        // A start ends at its deadline, or once the mode moved twice without
        // a pass seeing Insert: the insert came and went (Esc in the same
        // burst), or something else took nvim's modes. Held longer, the
        // gesture's carets stay and every caret pass stands aside.
        if (_multiCaretStarting && (PastDeadline(_multiCaretStartDeadline)
            || (mode != VimMode.Insert && sequence - _multiCaretStartSequence >= 2)))
        {
            _multiCaretStarting = false;
            DropGestureTyping();
        }

        if (mode != VimMode.Insert)
        {
            // Leaving insert ends a live session. A starting one is still on
            // its way in (out of visual through normal, then insert): its
            // carets are Visual Studio's to keep until then.
            _multiCaretLive = false;
            if (!_multiCaretStarting)
            {
                _caretWord = null;
            }

            return _multiCaretStarting;
        }

        if (_multiCaretStarting)
        {
            _multiCaretStarting = false;
            _multiCaretLive = true;
            _multiCaretLiveSequence = sequence;
            // The one caret application insert entry is owed would collapse
            // the carets onto nvim's cursor.
            Interlocked.Exchange(ref _applyOnceInInsert, 0);
            if (_heldForStart)
            {
                FlushHeldTyping(view);
            }
        }

        if (_multiCaretPending != null)
        {
            PlaceMultiCarets(view);
        }

        return _multiCaretLive;
    }

    /// <summary>
    /// UI thread, the active view's broker. Several selections the user made
    /// in normal or visual mode become a session. Blockwise visual is
    /// skipped: its ragged-$ draw is ours and uses the broker too.
    /// </summary>
    private void OnMultiSelectionChanged(object sender, EventArgs e)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        using var perf = Perf.Time("CursorSynchronizer.OnMultiSelectionChanged");

        if (_applying || _placingMultiCarets || _multiCaretLive || StillStarting()
            || TextDrivenDepth > 0)
        {
            return;
        }

        var view = _activeView;
        var broker = (view as ITextView2)?.MultiSelectionBroker;
        if (view == null || view.IsClosed || broker == null || !VSNeoSettings.Enabled)
        {
            return;
        }

        // The ragged $ block's per-line selections are ours, and an edit
        // landing under them (<C-v>jj$d draining while the cache already
        // reads Normal) shifts them: not a user's carets.
        if (view.Properties.ContainsProperty(RaggedBlockKey))
        {
            return;
        }

        // A flag beside the deadline, never the deadline alone: TickCount
        // runs negative after 25 days up, and a zero deadline read as live.
        bool caretCommand = _caretCommand
            && unchecked(Environment.TickCount - _caretCommandUntil) < 0
            && !view.Selection.IsEmpty;
        if (!broker.HasMultipleSelections && !caretCommand)
        {
            return;
        }

        var session = VSNeo_ExtensionPackage.Session;
        if (session == null || !session.IsReady)
        {
            return;
        }

        var state = session.State;
        bool normal = state.Mode == VimMode.Normal;
        bool charOrLineVisual = state.Mode == VimMode.Visual && state.VisualKind != '\x16';
        if (!normal && !charOrLineVisual)
        {
            return;
        }

        BeginGestureSession(session);
    }

    /// <summary>Visual Studio has the carets; nvim is asked into insert, and they are held until it arrives.</summary>
    private void BeginGestureSession(NvimSession session)
    {
        _caretCommand = false;
        _multiCaretStarting = true;
        _multiCaretStartDeadline = unchecked(Environment.TickCount + MultiCaretArmMs);
        _multiCaretStartSequence = session.State.ModeSequence;
        // Out of visual mode: the passes that would hide its cursor block
        // stand aside for the session from here on.
        if (_activeView != null)
        {
            VisualBlockCaretAdornment.For(_activeView)?.Hide();
        }

        Observe(session.RequestAsync("nvim_exec_lua", "vsneo.vs_carets()", Array.Empty<object>()));
    }

    /// <summary>
    /// UI thread, the command filter's Exec. Shift+Alt+. (<paramref name="all"/>
    /// false) and Shift+Alt+; started from a plain caret in normal mode, or
    /// repeated in the session that started: whole words, as Vim's * matches,
    /// never the word inside a longer identifier (Visual Studio's own matching
    /// took CreateDucks in ScenarioCreateDucks too). False leaves the command
    /// to Visual Studio: an explicit selection (visual mode, a mouse drag)
    /// keeps its text matching, as does a caret on no word.
    /// </summary>
    internal bool TryCaretCommand(bool all)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        using var perf = Perf.Time("CursorSynchronizer.TryCaretCommand");

        var view = _activeView;
        var broker = (view as ITextView2)?.MultiSelectionBroker;
        var session = VSNeo_ExtensionPackage.Session;
        if (view == null || view.IsClosed || broker == null || session == null || !session.IsReady
            || !VSNeoSettings.Enabled)
        {
            return false;
        }

        var snapshot = view.TextSnapshot;
        bool fresh = session.State.Mode == VimMode.Normal && !StillStarting() && !_multiCaretLive
            && !broker.HasMultipleSelections && view.Selection.IsEmpty;
        // The session this word started, as long as the primary selection
        // still holds the word: once typed over, the command is Visual
        // Studio's again.
        bool continuing = !fresh && _caretWord != null && (StillStarting() || _multiCaretLive)
            && broker.PrimarySelection.Extent.SnapshotSpan.GetText() == _caretWord;
        if (!fresh && !continuing)
        {
            return false;
        }

        // ponytail: the whole snapshot as a string per press - a gesture, not
        // typing; search the lines instead if it ever shows on huge files.
        string text = snapshot.GetText();
        int caretStart = -1;
        if (fresh)
        {
            if (!WholeWordMatches.WordAt(text, view.Caret.Position.BufferPosition.Position, out caretStart, out int length, star: true))
            {
                return false;
            }

            _caretWord = text.Substring(caretStart, length);
        }

        string word = _caretWord!;
        _placingMultiCarets = true;
        try
        {
            if (all)
            {
                var starts = WholeWordMatches.All(text, word);
                if (starts.Count == 0)
                {
                    // Every whole word typed over, the primary only inside
                    // a longer one: Visual Studio's matching then.
                    return false;
                }

                int primaryStart = fresh ? caretStart : broker.PrimarySelection.Start.Position.Position;
                var selections = new List<Selection>(starts.Count);
                Selection? primary = null;
                foreach (int s in starts)
                {
                    var selection = new Selection(new SnapshotSpan(snapshot, s, word.Length), false);
                    selections.Add(selection);
                    if (s == primaryStart)
                    {
                        primary = selection;
                    }
                }

                view.Selection.Mode = TextSelectionMode.Stream;
                broker.SetSelectionRange(selections, primary ?? selections[0]);
            }
            else if (fresh)
            {
                // The first press only selects the word, as Visual Studio's does.
                view.Selection.Mode = TextSelectionMode.Stream;
                view.Selection.Select(new SnapshotSpan(snapshot, caretStart, word.Length), false);
            }
            else
            {
                var taken = new HashSet<int>();
                foreach (var s in broker.AllSelections)
                {
                    taken.Add(s.Start.Position.Position);
                }

                int next = WholeWordMatches.Next(text, word, broker.PrimarySelection.Start.Position.Position, taken);
                if (next >= 0)
                {
                    var selection = new Selection(new SnapshotSpan(snapshot, next, word.Length), false);
                    broker.AddSelection(selection);
                    broker.TrySetAsPrimarySelection(selection);
                }
            }

            view.Caret.EnsureVisible();
        }
        finally
        {
            _placingMultiCarets = false;
        }

        if (fresh)
        {
            BeginGestureSession(session);
        }

        return true;
    }

    private void WatchMultiSelections(IWpfTextView view)
    {
        var broker = (view as ITextView2)?.MultiSelectionBroker;
        if (broker != null)
        {
            broker.MultiSelectionSessionChanged += OnMultiSelectionChanged;
        }
    }

    private void UnwatchMultiSelections(IWpfTextView view)
    {
        var broker = (view as ITextView2)?.MultiSelectionBroker;
        if (broker != null)
        {
            broker.MultiSelectionSessionChanged -= OnMultiSelectionChanged;
        }

        _multiCaretPending = null;
        _multiCaretStarting = false;
        _multiCaretLive = false;
        _caretWord = null;
        // Held text belongs to this view: typed into the next one, it would
        // be saved there.
        if (ReferenceEquals(_heldView, view))
        {
            _heldFlush?.Stop();
            _heldText = string.Empty;
            _heldView = null;
            _heldForStart = false;
        }
    }

    private void PlaceMultiCarets(IWpfTextView view)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        var flat = _multiCaretPending!;
        _multiCaretPending = null;

        // Byte columns of one file, written into another (focus moved while
        // the request was on its way): A's padding and c's deletions there.
        string? viewPath = view.TextBuffer.Properties.TryGetProperty(typeof(ITextDocument), out ITextDocument document)
            ? document.FilePath : null;
        if (_multiCaretPath != null && (viewPath == null
            || !string.Equals(NvimStateHub.NormalizePath(viewPath), NvimStateHub.NormalizePath(_multiCaretPath),
                StringComparison.OrdinalIgnoreCase)))
        {
            Log.Write("multi-caret: request for another document dropped");
            return;
        }

        var broker = (view as ITextView2)?.MultiSelectionBroker;
        if (broker == null)
        {
            Log.Write("multi-caret: this view has no multi-selection broker");
            return;
        }

        // Resolved on the snapshot nvim's byte columns describe, before the
        // padding and deletions below change it.
        var before = view.TextSnapshot;
        var carets = new List<(int Start, int End, int Pad)>(flat.Length / Stride);
        var primaryIndex = -1;
        for (int i = 0; i + Stride - 1 < flat.Length; i += Stride)
        {
            if (flat[i] < 0 || flat[i] >= before.LineCount)
            {
                continue;
            }

            var line = before.GetLineFromLineNumber(flat[i]);
            int start = Math.Min(ColumnMapper.ByteToChar(line, Math.Max(flat[i + 1], 0)), line.Length);
            int end = Math.Max(start, Math.Min(ColumnMapper.ByteToChar(line, Math.Max(flat[i + 2], 0)), line.Length));
            if (i / Stride == _multiCaretPrimary)
            {
                primaryIndex = carets.Count;
            }

            carets.Add((line.Start + start, line.Start + end, flat[i + 3]));
        }

        if (carets.Count == 0)
        {
            return;
        }

        _placingMultiCarets = true;
        try
        {
            // A's padding and c's deletion, made here rather than in nvim (see
            // vsneo.lua's multi-caret section), in one edit. The session's
            // insert has begun, so InsertUndoGroup counts it as part of the
            // insert: one u undoes the block insert, as in Vim.
            // Opened here as well (a no-op when the mirror's own ModeChanged
            // got there first): a mirror subscribed after this synchronizer
            // would begin the group after the edit, and u would leave the
            // block deleted.
            BufferMirror.TryGetForBuffer(view.TextBuffer)?.BeginInsertUndoGroup();
            var after = ApplyMultiCaretEdits(view, before, carets);

            var selections = new List<Selection>(carets.Count);
            foreach (var (start, end, pad) in carets)
            {
                // Translated through the edit: padding inserted at a line end
                // is passed (the caret goes after it), a deletion collapses
                // onto its start.
                var s = new SnapshotPoint(before, start).TranslateTo(after,
                    pad > 0 ? PointTrackingMode.Positive : PointTrackingMode.Negative);
                var e = pad == 0 ? new SnapshotPoint(before, end).TranslateTo(after, PointTrackingMode.Positive) : s;
                selections.Add(new Selection(new SnapshotSpan(s, e), false));
            }

            var primary = selections[primaryIndex >= 0 ? primaryIndex : 0];

            // The one caret application insert entry is owed would put a
            // single caret on nvim's cursor.
            Interlocked.Exchange(ref _applyOnceInInsert, 0);

            view.Selection.Mode = TextSelectionMode.Stream;
            broker.SetSelectionRange(selections, primary);
            view.Caret.EnsureVisible();
            _multiCaretLive = true;
            _multiCaretLiveSequence = VSNeo_ExtensionPackage.Session?.State.ModeSequence ?? 0;

            // nvim's cursor follows the primary caret, as it follows the
            // caret in any insert session.
            PushCaret(primary.InsertionPoint.Position, force: true);
            FlushHeldTyping(view);
        }
        catch (Exception ex)
        {
            Log.Write("multi-caret placement failed", ex);
        }
        finally
        {
            _placingMultiCarets = false;
        }
    }

    /// <summary>
    /// UI thread, the key path: typed text that must wait for the carets nvim
    /// is about to ask for. nvim's own cursors cascade the entering command
    /// (cw) as remote edits, and while those are unapplied typed text would
    /// be routed through nvim - which has set its cursors aside by then, so
    /// the letters landed at one line only. Typed into Visual Studio instead,
    /// they would land in the pre-deletion buffer. Held here (a string
    /// append, no I/O) and typed at every caret once they are placed, or at
    /// the one caret if no request comes.
    /// </summary>
    internal bool TryHoldTyping(IWpfTextView view, string text)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        if (!ReferenceEquals(view, _activeView))
        {
            return false;
        }

        // Letters held for a gesture's carets: later ones join them, even
        // once the mode cache reads Insert, or they would land first.
        if (_heldForStart && _heldText.Length > 0)
        {
            _heldText += text;
            return true;
        }

        if (_multiCaretLive || StillStarting())
        {
            return false;
        }

        // Once a letter is held, every later one is too, or it would land
        // ahead of the held ones (the cursors' push can clear HasCursors
        // with no request following it).
        if (_heldText.Length == 0 && _multiCaretPending == null && !MCursorAdornment.HasCursors(view))
        {
            return false;
        }

        // The hold is timed from the first letter, not the last: with no
        // carets coming, a fast typist would otherwise see nothing until
        // a pause.
        bool first = _heldText.Length == 0;
        _heldText += text;
        _heldView = view;
        if (_heldFlush == null)
        {
            _heldFlush = new System.Windows.Threading.DispatcherTimer(
                TimeSpan.FromMilliseconds(HeldTypingMs), UiPriority.KeyResponse,
                (_, _) => FlushHeldTyping(_activeView), view.VisualElement.Dispatcher);
        }

        if (first)
        {
            _heldFlush.Stop();
            _heldFlush.Start();
        }

        return true;
    }

    /// <summary>
    /// UI thread, the key path, outside insert: text typed after a gesture
    /// (Shift+Alt+;, Ctrl+Alt+click) before nvim has reached insert. Sent to
    /// nvim it would be inserted once, at nvim's cursor; held, it is typed
    /// at every caret when the session goes live, and dropped if it never
    /// does.
    /// </summary>
    internal bool TryHoldGestureTyping(IWpfTextView view, string text)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        if (!StillStarting() || !ReferenceEquals(view, _activeView))
        {
            return false;
        }

        _heldText += text;
        _heldView = view;
        _heldForStart = true;
        return true;
    }

    private void DropGestureTyping()
    {
        if (_heldForStart)
        {
            Log.Write("multi-caret: the gesture never reached insert; " + _heldText.Length + " typed chars dropped");
            _heldText = string.Empty;
            _heldView = null;
            _heldForStart = false;
        }
    }

    /// <summary>UI thread. The held typing, at every selection (one when no carets came).</summary>
    private void FlushHeldTyping(IWpfTextView? view)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        using var perf = Perf.Time("CursorSynchronizer.FlushHeldTyping");

        _heldFlush?.Stop();
        string text = _heldText;
        var heldView = _heldView;
        _heldText = string.Empty;
        _heldView = null;
        _heldForStart = false;
        // Only into the view it was typed in: focus moved on means dropped.
        if (text.Length == 0 || view == null || view.IsClosed || !ReferenceEquals(view, heldView))
        {
            return;
        }

        try
        {
            var broker = (view as ITextView2)?.MultiSelectionBroker;
            var selections = broker != null
                ? new List<Selection>(broker.AllSelections)
                : new List<Selection> { new Selection(view.Caret.Position.BufferPosition) };
            // Matched by index: after the edit the broker's primary lives on
            // the new snapshot, and Selection equality includes the snapshot.
            int primaryIndex = broker != null ? selections.IndexOf(broker.PrimarySelection) : 0;
            var before = view.TextSnapshot;
            ITextSnapshot after;
            using (var edit = view.TextBuffer.CreateEdit())
            {
                foreach (var selection in selections)
                {
                    var span = selection.Extent.SnapshotSpan.TranslateTo(before, SpanTrackingMode.EdgeInclusive);
                    edit.Replace(span, text);
                }

                after = edit.Apply();
            }

            if (broker != null && selections.Count > 1)
            {
                var moved = new List<Selection>(selections.Count);
                foreach (var selection in selections)
                {
                    var point = selection.Extent.SnapshotSpan.End.TranslateTo(after, PointTrackingMode.Positive);
                    moved.Add(new Selection(point));
                }

                _placingMultiCarets = true;
                try
                { broker.SetSelectionRange(moved, moved[primaryIndex >= 0 ? primaryIndex : 0]); }
                finally { _placingMultiCarets = false; }
            }
        }
        catch (Exception ex)
        {
            Log.Write("held typing failed", ex);
        }
    }

    /// <summary>
    /// UI thread, before any key that is not plain text: Escape, an insert
    /// mapping, i_CTRL-O, &lt;C-w&gt;, and every command (Backspace, Enter,
    /// the arrows). Held letters were typed first, so they land first -
    /// inside the insert, its capture and its undo group. A field read when
    /// nothing is held.
    /// </summary>
    internal void FlushHeldTypingBeforeKey(IWpfTextView view)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        // Held for a gesture still starting: there are no live carets to
        // type at yet; the key goes on to nvim and the text waits.
        if (_heldText.Length > 0 && ReferenceEquals(view, _heldView) && !(_heldForStart && !_multiCaretLive))
        {
            FlushHeldTyping(view);
        }
    }

    /// <summary>
    /// UI thread, the key paths. Space, Enter and Backspace typed while
    /// letters are held join them (Backspace drops the last one) instead of
    /// releasing them at one caret before the rest exist. Enter is a plain
    /// line break here, without Visual Studio's smart indent. Right after a
    /// gesture Space and Enter are held as the first key too: nvim is still
    /// in normal or visual mode, where they are motions.
    /// </summary>
    internal bool TryHoldKey(IWpfTextView view, string key)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        if (_heldForStart)
        {
            // Drops text held past the deadline; without it a gesture nvim
            // never answered went on taking these keys.
            StillStarting();
        }

        if (_heldText.Length == 0)
        {
            return key switch
            {
                "<Space>" => TryHoldGestureTyping(view, " "),
                "<CR>" => TryHoldGestureTyping(view, LineBreakAtCaret(view)),
                _ => false,
            };
        }

        if (!ReferenceEquals(view, _heldView))
        {
            return false;
        }

        switch (key)
        {
            case "<Space>":
                return TryHoldTyping(view, " ");
            case "<CR>":
                return TryHoldTyping(view, LineBreakAtCaret(view));
            case "<BS>":
                int cut = _heldText.Length >= 2
                    && (char.IsLowSurrogate(_heldText[_heldText.Length - 1]) || _heldText.EndsWith("\r\n", StringComparison.Ordinal))
                    ? 2 : 1;
                _heldText = _heldText.Substring(0, _heldText.Length - cut);
                return true;
            default:
                return false;
        }
    }

    /// <summary>
    /// The caret line's own line break (its previous line's on the last
    /// line), as Visual Studio's Enter copies it; the option only for a
    /// one-line file.
    /// </summary>
    private static string LineBreakAtCaret(IWpfTextView view)
    {
        var line = view.Caret.Position.BufferPosition.GetContainingLine();
        if (line.LineBreakLength == 0 && line.LineNumber > 0)
        {
            line = line.Snapshot.GetLineFromLineNumber(line.LineNumber - 1);
        }

        return line.LineBreakLength > 0 ? line.GetLineBreakText() : view.Options.GetNewLineCharacter();
    }

    /// <summary>
    /// The pad &gt; 0 (spaces appended) and pad &lt; 0 (span deleted) edits,
    /// applied together; returns the snapshot after them, or
    /// <paramref name="before"/> when there were none.
    /// </summary>
    private static ITextSnapshot ApplyMultiCaretEdits(
        IWpfTextView view, ITextSnapshot before, List<(int Start, int End, int Pad)> carets)
    {
        bool any = false;
        foreach (var c in carets)
        {
            if (c.Pad > 0 || (c.Pad < 0 && c.End > c.Start))
            {
                any = true;
                break;
            }
        }

        if (!any)
        {
            return before;
        }

        using var edit = view.TextBuffer.CreateEdit();
        foreach (var (start, end, pad) in carets)
        {
            if (pad > 0)
            {
                edit.Insert(start, new string(' ', pad));
            }
            else if (pad < 0 && end > start)
            {
                edit.Delete(start, end - start);
            }
        }

        return edit.Apply();
    }
}
