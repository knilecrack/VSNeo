using System;
using System.Collections.Generic;
using System.Threading;
using Microsoft.VisualStudio.Text.Editor;
using Microsoft.VisualStudio.Text.Formatting;

namespace VSNeo_Extension.Editor;

// Follow-scrolls and amplified edge jumps, decided from Visual Studio geometry.
internal sealed partial class ViewportSynchronizer
{
    /// <summary>
    /// A follow-scroll - nvim moving its window a row or two because its
    /// cursor left it - is decided here, from Visual Studio's own layout,
    /// never applied as reported. Returns true when handled.
    ///
    /// nvim's window is sized in rows of LineHeight, but Visual Studio's
    /// lines are not always that tall: CodeLens puts a strip of space above
    /// every member, and other line transforms do the same. The view then
    /// shows fewer lines than nvim's window holds, and the two scroll at
    /// different moments. Holding j, Visual Studio scrolled its caret back
    /// into view line by line (EnsureVisible) while nvim, whose taller
    /// window still held its cursor, did nothing - then nvim's own edge
    /// scroll arrived with a topline far above the view, applied, and
    /// dragged it back up; the caret was off screen again, and it repeated.
    /// So the scroll bar bounced in C# files with CodeLens on.
    ///
    /// Recognised from nvim's side alone, so a mismatch cannot hide it: the
    /// topline stepped by a row or two since nvim's previous report, and
    /// the cursor now sits at the configured offset from that edge. That
    /// excludes &lt;C-e&gt;/&lt;C-y&gt;, which leave the cursor mid-window.
    /// Padding is checked against laid-out lines. If it is already satisfied,
    /// the view stays; otherwise the cursor line goes to the padded edge -
    /// gliding when smooth scrolling is on, else instantly - or, with the
    /// opt-in vsneo_edge_jump and scrolloff zero, to the centre. An instant
    /// move tells nvim the resulting topline at once, since the layout
    /// capture is starved while a key repeats; a glide's landing is captured.
    /// </summary>
    private bool HandleFollowScroll(IWpfTextView view, ITextViewLineCollection? lines,
                                    int nvimTop, int previousNvimTop)
    {
        if (previousNvimTop < 0 || lines == null || lines.Count == 0)
        {
            return false;
        }

        if (nvimTop == previousNvimTop)
        {
            return false;
        }

        var session = VSNeo_ExtensionPackage.Session;
        if (session == null)
        {
            return false;
        }

        var snapshot = view.TextSnapshot;
        int cursor = session.State.CursorLine;
        if (cursor < 0 || cursor >= snapshot.LineCount)
        {
            return false;
        }

        int nvimHeight = Volatile.Read(ref _sentHeight);
        if (nvimHeight <= 0)
        {
            nvimHeight = HeightInRows(view);
        }

        int padding = Math.Min(session.State.Scrolloff, Math.Max(0, (nvimHeight - 1) / 2));

        int low = Math.Min(Math.Min(previousNvimTop, nvimTop), cursor);
        int high = Math.Max(Math.Max(previousNvimTop, nvimTop), cursor);
        var folds = FoldsIn(view, low, high);

        int step = folds.RowsBetween(previousNvimTop, nvimTop);
        if (step == 0 || step < -2 || step > 2)
        {
            return false;
        }

        int rowsToCursor = folds.RowsBetween(nvimTop, cursor);
        bool follows = step > 0
            ? rowsToCursor >= nvimHeight - padding - 1
            : rowsToCursor <= padding;
        if (!follows)
        {
            return false;
        }

        // Right after a remote edit (o, yyp, p on the bottom row) the drain
        // ran just ahead of this report and the view has not laid out the
        // new snapshot: asking the old lines about a new point throws. The
        // plain path below applies nvim's topline without that lookup.
        if (lines.FormattedSpan.Snapshot != snapshot)
        {
            return false;
        }

        // Centred only for the opt-in edge jump; otherwise the cursor line
        // lands at the padded edge, one line per j/k as in Vim.
        bool centre = padding == 0 && session.State.EdgeJump;
        bool below = step > 0;
        var scroller = SmoothScroller.For(view);
        bool gliding = SmoothScroller.IsAnimating(view);
        int currentTop = FirstFullyVisibleLine(lines);
        var cursorPoint = snapshot.GetLineFromLineNumber(cursor).Start;

        // Mid-glide the laid-out lines are a waypoint: the padding always
        // looks missing there, so only the glide's target is checked.
        if (!gliding && !centre && HasScrollPadding(view, lines,
                lines.GetTextViewLineContainingBufferPosition(cursorPoint),
                RequiredScrollPadding(view, cursor, padding, below), below))
        {
            Infrastructure.Log.Key("scroll: nvim top " + nvimTop + " follows cursor " + cursor
                + ", padding satisfied - view stays at " + currentTop);
            SendToplineIfNew(view, currentTop, nvimTop);

            // The view did not move, so the capture still holds its cut-off
            // first line: flushed, nvim's window went back to it and
            // 'scrolloff' put the cursor back up - every j at the edge.
            MarkLayoutSent(view);
            return true;
        }

        if (centre)
        {
            // The opt-in half-screen jump wins over a running glide. Only it
            // leaves nvim's one-line reports stale behind it; a one-line move
            // matches nvim's own window, so only it arms the guard.
            scroller.Cancel();
            Volatile.Write(ref _captureStale, 1);
            Volatile.Write(ref _edgeJumpGuardUntil, unchecked(Environment.TickCount + EdgeJumpGuardMs));
            view.DisplayTextLineContainingBufferPosition(cursorPoint,
                Math.Max(0, (view.ViewportHeight - view.LineHeight) / 2), ViewRelativePosition.Top);
            SendToplineIfNew(view, FirstFullyVisibleLine(view.TextViewLines), nvimTop);
            MarkLayoutSent(view);
            return true;
        }

        // This report runs before the caret update of the same push, so the
        // edge step is taken here, in rows (SmoothScroller.EdgeStep): a glide
        // that a held key keeps retargeting, or one instant move. A glide's
        // landing reaches nvim through the layout capture.
        var result = scroller.EdgeStep(cursor, session.State.Scrolloff, below);
        if (result == SmoothScroller.EdgeStepResult.Glide)
        {
            // Recorded as nvim's, so the landing's capture sends a topline
            // only if it differs from the one nvim already has.
            _sentTop = nvimTop;
            Volatile.Write(ref _captureStale, 1);
            Infrastructure.Log.Key("scroll: nvim top " + nvimTop + " follows cursor " + cursor + " - gliding");
            return true;
        }

        int newTop = FirstFullyVisibleLine(view.TextViewLines);
        if (result == SmoothScroller.EdgeStepResult.Instant)
        {
            Volatile.Write(ref _captureStale, 1);
        }

        Infrastructure.Log.Key("scroll: nvim top " + nvimTop + " follows cursor " + cursor
            + " - edge step " + result + ", view top " + currentTop + " -> " + newTop);
        SendToplineIfNew(view, newTop, nvimTop);
        MarkLayoutSent(view);
        return true;
    }

    /// <summary>
    /// A key moved (or edited at) a caret the view had been scrolled away
    /// from: scroll back to nvim's window, the last one the caret was seen
    /// in, when it holds <paramref name="toLine"/>. False - and the caller's
    /// EnsureVisible decides - when it does not (a stale report, or a jump
    /// whose own scroll report already ran), or a scroll is under way.
    /// Instant: the caller runs EnsureVisible right after, which a glide
    /// would skip (CodeLens: the view holds fewer rows than nvim's window).
    /// Counted as sent, like ApplyScroll's: nvim already has this topline.
    /// Rows from the viewport, folds ignored - only a plausibility check.
    /// UI thread.
    /// </summary>
    internal bool ReturnToNvimWindow(IWpfTextView view, int toLine)
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        var state = VSNeo_ExtensionPackage.Session?.State;
        if (state == null || !ReferenceEquals(view, _view) || view.IsClosed || view.InLayout
            || SmoothScroller.IsAnimating(view)
            || !CursorSynchronizer.IsOffScreen(view, view.Caret.Position.BufferPosition))
        {
            return false;
        }

        int top = state.TopLine;
        var snapshot = view.TextSnapshot;
        if (top < 0 || top >= snapshot.LineCount || toLine < top || toLine >= top + HeightInRows(view))
        {
            return false;
        }

        Infrastructure.Log.Key("viewport: returning to nvim's window, top " + top + ", caret line " + toLine);
        Volatile.Write(ref _captureStale, 1);
        _sentTop = top;
        view.DisplayTextLineContainingBufferPosition(
            snapshot.GetLineFromLineNumber(top).Start, 0.0, ViewRelativePosition.Top);
        return true;
    }

    /// <summary>
    /// Visual Studio owns the viewport (vim.g.vsneo_viewport_owner = 'vs'):
    /// brings the caret, just moved to <paramref name="toLine"/>, on screen
    /// the way Vim would, without nvim telling it where. Already on screen
    /// with its 'scrolloff' padding: nothing. Off screen or in the padding by
    /// up to half a screen: scroll just far enough (SmoothScroller.EdgeStep,
    /// the same step a j past the edge takes, padding included). Further:
    /// centre it, as nvim does for a jump that far. Counts screen rows, so a
    /// collapsed region is one.
    ///
    /// Under a glide only the edge step runs, against the glide's target: a
    /// scroll command's glide already holds the caret, and a held j retargets
    /// its own edge glide. Under a wheel glide nothing does - its landing
    /// brings a moved caret on screen. <paramref name="fromLine"/> is the line
    /// the caret left, -1 when unknown. UI thread.
    /// </summary>
    internal void RevealCaret(IWpfTextView view, int fromLine, int toLine)
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        RevealCaret(view, fromLine, toLine, retried: false);
    }

    private void RevealCaret(IWpfTextView view, int fromLine, int toLine, bool retried)
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        var state = VSNeo_ExtensionPackage.Session?.State;
        if (SmoothScroller.IsWheeling(view))
        {
            return;
        }

        if (SmoothScroller.IsAnimating(view))
        {
            if (state != null && fromLine >= 0 && toLine != fromLine)
            {
                int glideRows = HeightInRows(view);
                int glidePad = Math.Max(0, Math.Min(state.Scrolloff, (glideRows - 1) / 2));
                var scroller = SmoothScroller.For(view);

                // Further than half a screen outside the window the glide is
                // headed for, it is a far jump made mid-glide (n pressed
                // twice): centred like any other, by retargeting. The edge
                // step put every second match on the last row.
                int glideTop = scroller.TargetTopLine();
                if (glideTop >= 0)
                {
                    int outside = toLine < glideTop
                        ? FoldsIn(view, toLine, glideTop).RowsBetween(toLine, glideTop)
                        : FoldsIn(view, glideTop, toLine).RowsBetween(glideTop, toLine) - (glideRows - 1);
                    if (outside > Math.Max(1, glideRows / 2))
                    {
                        int centred = CentredTop(view, toLine, glideRows);
                        Infrastructure.Log.Key("viewport: revealing caret line " + toLine + " mid-glide, centred at top " + centred);
                        if (!scroller.ScrollTo(centred))
                        {
                            // No animation for nvim's scrolls, only the edge
                            // glide that was running: placed at once.
                            scroller.Cancel();
                            view.DisplayTextLineContainingBufferPosition(
                                view.TextSnapshot.GetLineFromLineNumber(centred).Start, 0.0, ViewRelativePosition.Top);
                            view.Caret.EnsureVisible();
                        }

                        return;
                    }
                }

                scroller.EdgeStep(toLine, glidePad, toLine > fromLine);
            }

            return;
        }

        var lines = view.TextViewLines;
        if (state == null || view.IsClosed || view.InLayout || lines == null || lines.Count == 0
            || lines.FormattedSpan.Snapshot != view.TextSnapshot)
        {
            view.Caret.EnsureVisible();

            // The caret apply runs right behind the mirror's drain (p, o),
            // before the view has laid out the new snapshot: EnsureVisible
            // alone knows no 'scrolloff' and centres nothing, and nvim's own
            // topline is not reported in this mode. Once more after the
            // layout, if the caret is still on that line.
            if (!retried && state != null && !view.IsClosed)
            {
                _ = view.VisualElement.Dispatcher.BeginInvoke(
                    Infrastructure.UiPriority.KeyResponse,
                    new Action(() =>
                    {
                        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
                        if (!view.IsClosed
                            && view.Caret.Position.BufferPosition.GetContainingLine().LineNumber == toLine)
                        {
                            RevealCaret(view, fromLine, toLine, retried: true);
                        }
                    }));
            }

            return;
        }

        int first = FirstFullyVisibleLine(lines);
        int last = LastFullyVisibleLine(lines);
        int rows = HeightInRows(view);
        int pad = Math.Max(0, Math.Min(state.Scrolloff, (rows - 1) / 2));
        int half = Math.Max(1, rows / 2);

        // Rows between the caret and the nearer edge, past it (positive) or
        // inside it (zero or negative): a fold between them is one row.
        bool below = toLine > last || (toLine >= first && 2 * toLine > first + last);
        int beyond = below
            ? FoldsIn(view, last, toLine).RowsBetween(last, toLine)
            : FoldsIn(view, toLine, first).RowsBetween(toLine, first);

        if (beyond <= half)
        {
            // Covers "already padded" too: EdgeStep moves nothing then.
            var result = SmoothScroller.For(view).EdgeStep(toLine, pad, below);
            if (result != SmoothScroller.EdgeStepResult.Glide)
            {
                view.Caret.EnsureVisible();   // long lines: the column
            }

            return;
        }

        var snapshot = view.TextSnapshot;
        int top = CentredTop(view, toLine, rows);
        Infrastructure.Log.Key("viewport: revealing caret line " + toLine + ", centred at top " + top);
        Volatile.Write(ref _captureStale, 1);
        if (!SmoothScroller.For(view).ScrollTo(top))
        {
            view.DisplayTextLineContainingBufferPosition(
                snapshot.GetLineFromLineNumber(top).Start, 0.0, ViewRelativePosition.Top);
            view.Caret.EnsureVisible();
        }
    }

    /// <summary>The topline that centres <paramref name="toLine"/> in a view of <paramref name="rows"/> rows.</summary>
    private int CentredTop(IWpfTextView view, int toLine, int rows)
    {
        int half = Math.Max(1, rows / 2);
        int top = FoldsIn(view, Math.Max(0, toLine - rows), toLine).LineRowsAbove(toLine, half);

        // Never past the last topline nvim can show (the last line on the
        // bottom row), as nvim places G: centred there, half the view was
        // blank, the capture counted it past the end and sent nothing, and
        // H/M/L worked on a window half a screen off.
        int lastLine = view.TextSnapshot.LineCount - 1;
        int maxTop = FoldsIn(view, Math.Max(0, lastLine - rows), lastLine).LineRowsAbove(lastLine, rows - 1);
        return Math.Max(0, Math.Min(top, maxTop));
    }

    /// <summary>The last line wholly on screen; see FirstFullyVisibleLine.</summary>
    private static int LastFullyVisibleLine(ITextViewLineCollection lines)
    {
        int found = -1;
        foreach (var line in lines)
        {
            if (line.VisibilityState == VisibilityState.FullyVisible)
            {
                found = line.End.GetContainingLine().LineNumber;
            }
        }

        return found >= 0 ? found : lines.LastVisibleLine.End.GetContainingLine().LineNumber;
    }

    /// <summary>
    /// A move to the bottom edge leaves the first line cut off, and the
    /// layout capture reads that partial line as the topline: sent through
    /// note_viewport, it put nvim's cursor one row outside its window, which
    /// nvim clamps. nvim has already heard the real topline from
    /// SendToplineIfNew (or had it), so this layout counts as sent.
    /// </summary>
    private void MarkLayoutSent(IWpfTextView view)
    {
        var lines = view.TextViewLines;
        if (lines != null && lines.Count > 0)
        {
            _sentTop = lines.FirstVisibleLine.Start.GetContainingLine().LineNumber;
        }
    }

    /// <summary>
    /// The first line wholly on screen. After a scroll to the bottom edge the
    /// first visible line is cut off, and sending that one gave nvim a topline
    /// that would put its cursor off its window: refused, never echoed.
    /// </summary>
    private static int FirstFullyVisibleLine(ITextViewLineCollection? lines)
    {
        if (lines == null || lines.Count == 0)
        {
            return -1;
        }

        foreach (var line in lines)
        {
            if (line.VisibilityState == VisibilityState.FullyVisible)
            {
                return line.Start.GetContainingLine().LineNumber;
            }
        }

        return lines.FirstVisibleLine.Start.GetContainingLine().LineNumber;
    }

    /// <summary>
    /// SendAmplifiedTopline, unless nvim already has that topline: set_topline
    /// then changes nothing, no WinScrolled echo comes back, and the recorded
    /// echo stayed behind to swallow a later genuine scroll to that line.
    /// Either way the topline is recorded as sent, so the next capture does
    /// not send it round through note_viewport instead.
    /// </summary>
    private void SendToplineIfNew(IWpfTextView view, int topLine, int nvimTop)
    {
        if (topLine < 0)
        {
            return;
        }

        if (topLine == nvimTop)
        {
            _sentTop = nvimTop;
            return;
        }

        SendAmplifiedTopline(view, topLine);
    }

    private int RequiredScrollPadding(IWpfTextView view, int cursor, int padding, bool below)
    {
        int last = view.TextSnapshot.LineCount - 1;
        int available = below
            ? FoldsIn(view, cursor, last).RowsBetween(cursor, last)
            : FoldsIn(view, 0, cursor).RowsBetween(0, cursor);
        return Math.Min(padding, Math.Max(0, available));
    }

    private static bool HasScrollPadding(IWpfTextView view, ITextViewLineCollection lines,
        ITextViewLine? cursorLine, int required, bool below)
    {
        if (cursorLine == null || cursorLine.VisibilityState == VisibilityState.Hidden
            || cursorLine.TextTop < view.ViewportTop || cursorLine.TextBottom > view.ViewportBottom)
        {
            return false;
        }

        int cursorIndex = -1;
        for (int i = 0; i < lines.Count; i++)
        {
            if (ReferenceEquals(lines[i], cursorLine))
            { cursorIndex = i; break; }
        }

        if (cursorIndex < 0)
        {
            return false;
        }

        int visible = 0;
        int lineIndex = cursorIndex + (below ? 1 : -1);
        while (lineIndex >= 0 && lineIndex < lines.Count && visible < required)
        {
            var line = lines[lineIndex];
            if (line.TextTop < view.ViewportTop || line.TextBottom > view.ViewportBottom)
            {
                break;
            }

            if (line.VisibilityState != VisibilityState.Hidden)
            {
                visible++;
            }

            lineIndex += below ? 1 : -1;
        }

        return visible >= required;
    }

    /// <summary>
    /// Tells nvim the topline an amplified edge jump just scrolled to, now.
    ///
    /// It used to ride the layout capture, whose Flush waits DebounceMs
    /// after the last layout - and a held j lays out on every repeat,
    /// faster than that, so the flush never came until the key was let go
    /// (measured: 200-700 ms late). nvim's window meanwhile kept its own
    /// topline and went on scrolling a line per j; once the edge-jump
    /// guard lapsed those reports applied, dragging the view back up
    /// until the two met, then the next jump went down again.
    ///
    /// Only the topline: note_viewport also rejoins nvim's cursor to the
    /// caret, and mid-repeat the caret lags nvim's cursor by the keys in
    /// flight, so rejoining would step nvim back. vsneo.set_topline keeps
    /// the cursor and refuses a topline that would leave it off screen.
    /// Recorded as sent and as an echo, so neither the next capture nor
    /// nvim's WinScrolled report sends it round again. UI thread.
    /// </summary>
    private void SendAmplifiedTopline(IWpfTextView view, int topLine)
    {
        var session = VSNeo_ExtensionPackage.Session;
        if (session == null || !session.IsReady)
        {
            return;
        }

        // Past the end of what nvim can show: Flush's pastEnd logic
        // suspends sync there, exactly as after a wheel scroll past the end.
        if (IsPastNvimEnd(view, topLine, HeightInRows(view)))
        {
            return;
        }

        _sentTop = topLine;
        lock (_sentEchoes)
        {
            long cutoff = DateTime.UtcNow.Ticks - EchoWindowTicks;
            _sentEchoes.RemoveAll(e => e.Value < cutoff);
            _sentEchoes.Add(new KeyValuePair<int, long>(topLine, DateTime.UtcNow.Ticks));
        }

        Infrastructure.Log.Key("scroll: amplified topline " + topLine + " sent to nvim");
        Observe(session.RequestAsync("nvim_exec_lua", "vsneo.set_topline(...)", new object[] { topLine + 1 }));
    }

    /// <summary>
    /// Turns nvim's one-line edge scroll into a half-screen jump and returns
    /// whether it did. Opt-in (vim.g.vsneo_edge_jump, scrolloff 0 only): it
    /// was the default while per-line follow-scrolls still bounced, and
    /// HandleFollowScroll fixed that at the root. Recognising the case: the window moved by a line or
    /// two (anything bigger is zz, &lt;C-d&gt; or a jump, applied exactly) and
    /// the cursor sits at the window edge in the scroll direction. The last
    /// condition is what excludes &lt;C-e&gt;/&lt;C-y&gt;, which scroll one line
    /// but leave the cursor mid-window - unless the cursor was already pinned
    /// to the edge, where one &lt;C-e&gt; centers it; that is accepted.
    ///
    /// The jump lands the caret mid-view. Near the end of the file it can
    /// scroll past where nvim's window can follow: Visual Studio lets the
    /// last line rise into the middle of the view (wheel scrolling does the
    /// same), and Flush's pastEnd logic suspends nvim scroll sync while the
    /// view sits there, exactly as after a wheel gesture past the end.
    /// </summary>
    private bool AmplifyEdgeScroll(IWpfTextView view, ITextViewLineCollection? lines, ref int topLine)
    {
        if (lines == null || lines.Count == 0)
        {
            return false;
        }

        int currentTop = lines.FirstVisibleLine.Start.GetContainingLine().LineNumber;
        if (topLine == currentTop)
        {
            return false;
        }

        var session = VSNeo_ExtensionPackage.Session;
        if (session == null || session.State.Scrolloff > 0 || !session.State.EdgeJump)
        {
            return false;
        }

        // The hub's cursor, not the caret: the push that carried this scroll
        // also carried the cursor, but the caret here is only updated after
        // this method returns.
        int caret = session.State.CursorLine;
        if (caret < 0 || caret >= view.TextSnapshot.LineCount)
        {
            return false;
        }

        // All of it in screen rows: a collapsed region is one row, in
        // Visual Studio and in nvim alike. Counted in buffer lines, a fold
        // on screen made a caret mid-view look like one on the edge (and
        // the reverse), a scroll past a fold look like a jump, and the
        // "centered" topline land anywhere but the centre.
        int height = HeightInRows(view);
        int low = Math.Min(Math.Min(currentTop, topLine), caret);
        int high = Math.Max(Math.Max(currentTop, topLine), caret);
        var folds = FoldsIn(view, low - height, high);

        int delta = folds.RowsBetween(currentTop, topLine);
        if (delta == 0 || delta < -2 || delta > 2)
        {
            return false;
        }

        int rowsFromTop = folds.RowsBetween(topLine, caret);
        bool atBottomEdge = delta > 0 && rowsFromTop >= height - 2;
        bool atTopEdge = delta < 0 && rowsFromTop <= 1;
        if (!atBottomEdge && !atTopEdge)
        {
            return false;
        }

        int centered = folds.LineRowsAbove(caret, height / 2);
        // Clamped to the last line, not lineCount - height: the jump may
        // deliberately scroll past nvim's range so the end of the file sits
        // mid-view. nvim cannot represent that topline, so nothing is sent
        // and Flush's pastEnd check suspends sync until the view returns.
        int maxTop = view.TextSnapshot.LineCount - 1;
        if (centered > maxTop)
        {
            centered = maxTop;
        }

        if (centered < 0)
        {
            centered = 0;
        }

        if (centered == currentTop)
        {
            return false;   // clamped at a file edge
        }

        Volatile.Write(ref _edgeJumpGuardUntil, unchecked(Environment.TickCount + EdgeJumpGuardMs));
        topLine = centered;
        return true;
    }
}
