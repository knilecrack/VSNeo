using System;
using System.Collections.Generic;
using System.Threading;
using Microsoft.VisualStudio.Shell;
using Microsoft.VisualStudio.Text;
using Microsoft.VisualStudio.Text.Editor;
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
    private int _multiCaretDeadline;     // TickCount; a request whose insert never came is dropped

    // Visual Studio made the carets and nvim was asked into insert: they are
    // held until it arrives, or until the deadline if it never does.
    private bool _multiCaretStarting;
    private int _multiCaretStartDeadline;

    private bool _multiCaretLive;        // in insert with the carets: they are the typist's
    private bool _placingMultiCarets;    // our own broker calls, not a user gesture
    private string? _caretWord;          // the word Shift+Alt+. / ; started from, whole-word matched
    private bool _caretCommand;          // an add-a-caret command is running...
    private int _caretCommandUntil;      // ...until this TickCount

    private const int MultiCaretArmMs = 1000;

    /// <summary>
    /// UI thread, the key paths. A field read: the user's insert mappings
    /// stand down while several carets are live (InsertKeyDecision), so the
    /// arrows, Home and End move all of them.
    /// </summary>
    internal bool MultiCaretSessionActive => _multiCaretLive || _multiCaretStarting;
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

    /// <summary>UI thread. Carets from vsneo_multi_carets, placed now or on the entry into insert.</summary>
    internal void ArmMultiCarets(int primary, int[] flat)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        _multiCaretPending = flat;
        _multiCaretPrimary = primary;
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

        int now = Environment.TickCount;
        if (_multiCaretPending != null && unchecked(now - _multiCaretDeadline) > 0)
        {
            _multiCaretPending = null;
        }

        if (_multiCaretStarting && unchecked(now - _multiCaretStartDeadline) > 0)
        {
            _multiCaretStarting = false;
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
            // The one caret application insert entry is owed would collapse
            // the carets onto nvim's cursor.
            Interlocked.Exchange(ref _applyOnceInInsert, 0);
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

        if (_applying || _placingMultiCarets || _multiCaretLive || _multiCaretStarting)
        {
            return;
        }

        var view = _activeView;
        var broker = (view as ITextView2)?.MultiSelectionBroker;
        if (view == null || view.IsClosed || broker == null || !VSNeoSettings.Enabled)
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
        bool fresh = session.State.Mode == VimMode.Normal && !_multiCaretStarting && !_multiCaretLive
            && !broker.HasMultipleSelections && view.Selection.IsEmpty;
        // The session this word started, as long as the primary selection
        // still holds the word: once typed over, the command is Visual
        // Studio's again.
        bool continuing = !fresh && _caretWord != null && (_multiCaretStarting || _multiCaretLive)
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
            if (!WholeWordMatches.WordAt(text, view.Caret.Position.BufferPosition.Position, out caretStart, out int length))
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
    }

    private void PlaceMultiCarets(IWpfTextView view)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        var flat = _multiCaretPending!;
        _multiCaretPending = null;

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
            // vsneo.lua's multi-caret section), in one edit, inside the insert
            // session's undo group: one u undoes the block insert, as in Vim.
            // The mirror opens that group from its own post on the mode push,
            // which can run after this one, so it is opened here first.
            if (view.TextBuffer.Properties.TryGetProperty(typeof(BufferMirror), out BufferMirror mirror))
            {
                mirror.BeginInsertUndoGroup();
            }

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

            // nvim's cursor follows the primary caret, as it follows the
            // caret in any insert session.
            PushCaret(primary.InsertionPoint.Position, force: true);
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
