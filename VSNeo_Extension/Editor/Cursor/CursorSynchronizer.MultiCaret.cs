using System;
using System.Collections.Generic;
using System.Threading;
using Microsoft.VisualStudio.Shell;
using Microsoft.VisualStudio.Text;
using Microsoft.VisualStudio.Text.Editor;
using VSNeo_Extension.Infrastructure;
using VSNeo_Extension.Nvim;

namespace VSNeo_Extension.Editor;

// vsneo.multi_caret: a Visual Studio selection on every match nvim found, for
// the length of one insert session. Insert typing is Visual Studio's, so it
// lands at every caret natively; this file only places the selections and
// keeps nvim's cursor reports from clearing them while insert lasts.
internal sealed partial class CursorSynchronizer
{
    // UI thread only. The request waits here until the mode cache reads
    // Insert: the notification and the mode push are separate messages, and
    // selections placed in normal mode are cleared by the next cursor report.
    private int[]? _multiCaretPending;   // {row, startByte, endByte} per match
    private int _multiCaretPrimary;
    private int _multiCaretDeadline;     // TickCount; a request whose insert never came is dropped
    private bool _multiCaretLive;        // placed; the carets are the typist's until insert ends

    private const int MultiCaretArmMs = 1000;

    /// <summary>UI thread. Matches from vsneo_multi_carets, placed now or on the entry into insert.</summary>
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
    /// UI thread, from every caret pass. True while the multi-caret session
    /// owns the view's caret and selections: the pass must not apply nvim's
    /// cursor (one caret) or reset the selection (which clears the rest).
    /// Leaving insert ends the session; the pass that follows clears the
    /// secondary selections through ResetSelection as for any other mode.
    /// </summary>
    private bool HoldForMultiCarets(IWpfTextView view, VimMode mode)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        if (_multiCaretPending != null
            && unchecked(Environment.TickCount - _multiCaretDeadline) > 0)
        {
            _multiCaretPending = null;
        }

        if (mode != VimMode.Insert)
        {
            _multiCaretLive = false;
            return false;
        }

        if (_multiCaretPending != null)
        {
            PlaceMultiCarets(view);
        }

        return _multiCaretLive;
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

        var snapshot = view.TextSnapshot;
        var selections = new List<Selection>(flat.Length / 3);
        Selection? primary = null;
        for (int i = 0; i + 2 < flat.Length; i += 3)
        {
            if (flat[i] < 0 || flat[i] >= snapshot.LineCount)
            {
                continue;
            }

            var line = snapshot.GetLineFromLineNumber(flat[i]);
            int start = Math.Min(ColumnMapper.ByteToChar(line, Math.Max(flat[i + 1], 0)), line.Length);
            int end = Math.Max(start, Math.Min(ColumnMapper.ByteToChar(line, Math.Max(flat[i + 2], 0)), line.Length));

            var selection = new Selection(new SnapshotSpan(line.Start + start, line.Start + end), false);
            selections.Add(selection);
            if (i / 3 == _multiCaretPrimary)
            {
                primary = selection;
            }
        }

        if (selections.Count == 0)
        {
            return;
        }

        // The one caret application insert entry is owed would put a single
        // caret on nvim's cursor; the primary selection's caret is pushed to
        // nvim instead (OnCaretPositionChanged), like any insert-mode move.
        Interlocked.Exchange(ref _applyOnceInInsert, 0);

        view.Selection.Mode = TextSelectionMode.Stream;
        broker.SetSelectionRange(selections, primary ?? selections[0]);
        view.Caret.EnsureVisible();
        _multiCaretLive = true;
    }
}
