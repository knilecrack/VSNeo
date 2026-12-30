using System;
using System.Globalization;
using System.Threading;
using Microsoft.VisualStudio.Shell;
using Microsoft.VisualStudio.Text.Editor;
using VSNeo_Extension.Infrastructure;
using VSNeo_Extension.Nvim;


namespace VSNeo_Extension.Editor;

// nvim's cursor report to the VS caret: the pending hop, the apply, and its latency.
internal sealed partial class CursorSynchronizer
{
    // How long a cursor position waits between nvim reporting it and the caret
    // actually moving - the UI thread hop every motion pays. Accumulated in
    // memory and reported in batches, because measuring per event with I/O
    // would cost more than the thing being measured.
    private static readonly System.Diagnostics.Stopwatch Clock =
        System.Diagnostics.Stopwatch.StartNew();
    private long _queuedTicks;
    private int _samples;
    private double _totalMs;
    private double _maxMs;
    private int _lastEnabled;

    private void OnNvimCursorMoved(int line, int byteColumn)
    {
        // nvim can move its own window (a file-mark jump, a cross-file
        // <C-o>, :b, gf) while Visual Studio keeps showing its document.
        // Reports from that other buffer describe a file this view is not
        // showing - one once clamped a 454-line report onto a 68-line
        // document and read as a caret slam to end of file. Dropped until
        // the snap-back (TextViewCreationListener) restores the expected
        // buffer. The hub path and the expected path are both normalized
        // with GetFullPath.
        // Visual Studio's own switch, not yet made in nvim: the report is the
        // previous document's cursor, and the view is already the new one.
        if (TextViewCreationListener.SwitchingNvimBuffer)
        {
            Volatile.Write(ref _pending, -1);
            return;
        }

        var expected = TextViewCreationListener.ExpectedNvimPath;
        if (expected != null)
        {
            var showing = _subscribedTo != null ? _subscribedTo.CurrentBufferPath : null;
            if (showing != null
                && !string.Equals(showing, expected, StringComparison.OrdinalIgnoreCase))
            {
                // The pending position belongs to the buffer that was on
                // screen; with nvim elsewhere it is stale, and the single
                // application allowed on the move into insert would slam the
                // caret onto it. Drop it with the report.
                Volatile.Write(ref _pending, -1);
                return;
            }
        }

        long packed = ((long)line << 32) | (uint)byteColumn;

        int ignoreUntil = Volatile.Read(ref _ignoreNvimCursorUntil);
        if (ignoreUntil != 0)
        {
            // The report that ends the distrust early: nvim echoing the caret
            // Visual Studio pushed after the switch. Anything else inside the
            // window is the buffer's old cursor being reported as though it
            // were news. The subtraction is deliberate: it stays correct when
            // TickCount wraps.
            if (packed == Interlocked.Read(ref _lastPushed)
                || unchecked(Environment.TickCount - ignoreUntil) >= 0)
            {
                Volatile.Write(ref _ignoreNvimCursorUntil, 0);
            }
            else
            {
                return;
            }
        }

        // This report's place on the wire; read inside the notification that
        // carried it, so it numbers exactly this push.
        long seq = VSNeo_ExtensionPackage.Session?.NotificationSeq ?? 0;

        Volatile.Write(ref _pending, packed);
        Volatile.Write(ref _pendingSeq, seq);
        Volatile.Write(ref _queuedTicks, Clock.ElapsedTicks);

        // The report an insert-mode correction was waiting for (see
        // ReapplyAfterEdit): the first one after the edit, while still fresh.
        long waitingFor = Interlocked.Read(ref _awaitReportAfter);
        if (waitingFor > 0 && seq > waitingFor
            && Interlocked.CompareExchange(ref _awaitReportAfter, 0, waitingFor) == waitingFor
            && unchecked(Environment.TickCount - Volatile.Read(ref _awaitDeadline)) < 0)
        {
            Volatile.Write(ref _applyOnceInInsert, 1);
        }

        if (Interlocked.Exchange(ref _applyScheduled, 1) == 1)
        {
            return;
        }

        var dispatcher = _dispatcher;
        if (dispatcher == null)
        {
            Volatile.Write(ref _applyScheduled, 0);
            return;
        }

        // Posted at KeyResponse priority rather than through
        // JoinableTaskFactory.SwitchToMainThreadAsync. An unjoined JoinableTask
        // has nobody blocking on it, so it queues behind Visual Studio's own
        // background work - measured at 373 ms average and 2954 ms worst case,
        // which is what made every motion and every mode change feel broken.
        // Input priority fixed that backlog but still sat below Render and
        // Normal: the caret waited out every layout pass and Visual Studio's
        // foreground work, 25-60 ms p50 (see UiPriority). A response to a
        // keystroke goes first.
        // VSTHRD001 recommends SwitchToMainThreadAsync precisely because it hides
        // the priority. Here the priority is the point, and it is measured.
#pragma warning disable VSTHRD001
        // The delegate is allocated once: this hop runs per caret move.
        var apply = _applyPendingAction ??= new Action(() =>
        {
            // Runs on the UI thread via the dispatcher hop; the analyzer
            // cannot prove that from inside the lambda, so assert it.
            ThreadHelper.ThrowIfNotOnUIThread();

            // Released before applying, so a position that arrives while we
            // are mid-apply schedules a fresh pass instead of being dropped.
            Volatile.Write(ref _applyScheduled, 0);
            ApplyPending();
        });
        _ = dispatcher.BeginInvoke(UiPriority.KeyResponse, apply);
#pragma warning restore VSTHRD001
    }

    // RPC thread only, where OnNvimCursorMoved runs.
    private Action? _applyPendingAction;

    /// <summary>
    /// Put the caret back where nvim has it, after something else moved it.
    ///
    /// Applying an edit displaces the caret: replacing a whole line, line break
    /// included, leaves Visual Studio's caret at the start of the *next* line.
    /// Normally nvim's own cursor move corrects that on the way through - which
    /// is why J looked fine - but an operator like x or cw leaves the cursor
    /// exactly where it was, so nvim reports no movement, nothing corrects it,
    /// and the caret is left a line down.
    /// </summary>
    public void ReapplyAfterEdit(long editSeq = 0)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        // In insert mode the correction must use nvim's cursor from *after*
        // this edit. nvim sends the edit first and the cursor push after it,
        // and the drain can run before that push has arrived - then _pending
        // still holds the cursor from before the edit. Applying it was the
        // "typed pr, the caret jumped back onto the r" bug: while keys are
        // routed through nvim (see HasUnappliedRemoteEdits) every typed letter
        // is such an edit, and each correction put the caret one letter back.
        // So when the report after the edit has not arrived, wait for it (for
        // a moment - see AwaitReportMs) instead of applying the stale one.
        // Not in replace mode: an edit that leaves nvim's cursor where it
        // was (<Del>) sends no report after it, so the wait never ended and
        // the caret stayed on the next line. The caret follows every report
        // there anyway (no apply-once gate), so applying the current one now
        // costs at most a letter's lag until the next report lands.
        var mode = VSNeo_ExtensionPackage.Session?.State.Mode ?? VimMode.Unknown;
        if (mode == VimMode.Insert
            && editSeq > 0 && Volatile.Read(ref _pendingSeq) <= editSeq)
        {
            Volatile.Write(ref _awaitDeadline, unchecked(Environment.TickCount + AwaitReportMs));
            Interlocked.Exchange(ref _awaitReportAfter, editSeq);
            return;
        }

        // An accepted nvim edit can land while Visual Studio owns the caret:
        // cw deletes its word *as* it enters insert, and characters typed in
        // the few milliseconds before the mode push arrives are fed to nvim
        // and come back through the mirror. Applying such an edit displaces
        // the caret - text removed back to the line start leaves Visual
        // Studio's caret at the start of the *next* line - and the usual
        // exactly one
        // application, same as the move into insert.
        // cursor after its own edit is authoritative, so allow exactly one
        // application, same as the move into insert.
        Volatile.Write(ref _applyOnceInInsert, 1);

        _afterEdit = true;
        try
        {
            ApplyPending(measure: false);
        }
        finally
        {
            _afterEdit = false;
        }
    }

    // UI thread: set while ReapplyAfterEdit's apply runs.
    private bool _afterEdit;

    private void ApplyPending(bool measure = true)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        using (Perf.Time("CursorSynchronizer.ApplyPending"))
        {
            ApplyPendingCore(measure);
        }

        // Only nvim-driven moves close a key's round trip; a correction after
        // an edit is not the answer to a keystroke.
        if (measure)
        {
            Perf.CaretLanded();
        }
    }

    private void ApplyPendingCore(bool measure)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        long started = Perf.Now;

        // Only real nvim-driven moves belong in the latency figure; a correction
        // after an edit would report the time since some unrelated motion.
        if (measure)
        {
            RecordHopLatency();
        }

        var view = _activeView;
        if (view == null || view.IsClosed)
        {
            return;
        }

        // Disabled, the caret is plain Visual Studio's (OnSettingsChanged).
        if (!VSNeoSettings.Enabled)
        {
            return;
        }

        // A report queued before a switch and applied after it: <C-o>'s own
        // key push (the definition's line) reached the dispatcher, Visual
        // Studio navigated back in the same UI-thread turn, and the apply then
        // put the previous file's line onto the document returned to. The
        // switch pushes this view's caret itself once nvim shows it.
        if (TextViewCreationListener.SwitchingNvimBuffer)
        {
            return;
        }

        // While the mouse is down the user owns the caret. An nvim redraw
        // landing mid-drag would snap the caret back and - in normal mode -
        // clear the selection being drawn, which is exactly what made
        // mouse selection impossible.
        // A gesture session turns live on the insert push even mid-drag: an
        // Alt+drag held past the start deadline otherwise lost its carets at
        // mouse-up, with nvim left in insert.
        var session = VSNeo_ExtensionPackage.Session;
        var mode = session == null ? VimMode.Unknown : session.State.Mode;
        if (HoldForMultiCarets(view, mode))
        {
            return;
        }

        if (MouseIsDown)
        {
            return;
        }

        // In insert mode Visual Studio owns the caret, and nvim's is a lagging
        // echo of it. Applying that echo back fights the typist: brace
        // completion inserts "()" and places the caret between them, but the
        // span carrying that text and the caret push are separate async
        // messages, so for a moment nvim's copy is short a character or two. It
        // clamps its cursor to the text it actually has, reports the clamped
        // position in the next redraw, and we would move the caret onto whatever
        // character sits there.
        //
        // The exception is the move *into* insert. A, I, o, O, cw and s are
        // normal-mode commands that reposition the cursor and only then change
        // mode, and that reposition is nvim's to make - refusing it is what left
        // A one column short of the end of the line. Exactly one application is
        // allowed per entry into insert; after that the typist owns the caret.
        // Not in replace mode: every key there goes to nvim (R, gR - see the
        // key processor), so nvim's cursor leads and the caret follows it.
        if (mode == VimMode.Insert
            && Interlocked.Exchange(ref _applyOnceInInsert, 0) == 0)
        {
            return;
        }

        // Even the one allowed application stands down while text typed here
        // is still on its way to nvim: its cursor then describes a buffer
        // missing the latest keystrokes, and applying it would move the
        // caret back over them. The caret here is the typist's and is right.
        if ((mode == VimMode.Insert || mode == VimMode.Replace)
            && view.TextBuffer.Properties.TryGetProperty(typeof(BufferMirror), out BufferMirror mirror)
            && mirror.HasLocalEditsInFlight)
        {
            return;
        }

        long packed = Volatile.Read(ref _pending);
        if (packed < 0)
        {
            return;
        }

        int line = (int)(packed >> 32);
        int byteColumn = (int)(uint)packed;

        var snapshot = view.TextSnapshot;
        if (snapshot.LineCount == 0)
        {
            return;
        }

        // The mirror can lag a keystroke behind on a large file. Clamping keeps
        // a stale position from throwing rather than just landing imprecisely.
        if (line >= snapshot.LineCount)
        {
            line = snapshot.LineCount - 1;
        }

        var snapshotLine = snapshot.GetLineFromLineNumber(line);
        int column = ColumnMapper.ByteToChar(snapshotLine, byteColumn);
        if (column > snapshotLine.Length)
        {
            column = snapshotLine.Length;
        }

        var target = snapshotLine.Start + column;

        // A collapsed outlining region is invisible to nvim: the mirrored
        // buffer holds every line, so nvim's cursor walks the hidden ones one
        // by one and the caret disappears into the fold. Snap the target the
        // way Vim treats a closed fold - as one line.
        target = SnapOutOfCollapsedRegion(view, target, out bool snapped);

        long prepEnd = Perf.Now;
        long moveEnd = prepEnd;
        long snapEnd = prepEnd;
        _applying = true;
        try
        {
            // The caret is often already where nvim says, and returning early on
            // that used to skip everything below - including resetting the
            // selection. Leaving a blockwise selection does not move the cursor,
            // so Ctrl+V left the view in box mode with no way back out, and the
            // editor stayed that way for good. The selection has to be reconciled
            // on every update, whether or not the caret moved.
            // The step is nvim's: in visual mode the caret sits at the
            // selection's end (linewise V: the next line's start), not on
            // nvim's previous cursor line.
            int toLine = target.GetContainingLine().LineNumber;
            int fromLine = _lastAppliedLine;
            _lastAppliedLine = toLine;
            if (view.Caret.Position.BufferPosition != target)
            {
                bool wasAway = IsOffScreen(view, view.Caret.Position.BufferPosition);
                view.Caret.MoveTo(target);

                // Visual Studio owns the viewport: it alone decides how far to
                // scroll for this move (no ReturnToNvimWindow: nvim's window
                // is only ever a copy of the view).
                if (VSNeo_ExtensionPackage.Session?.State.ViewportOwnedByVs == true)
                {
                    ViewportSynchronizer.Instance?.RevealCaret(view, fromLine, toLine);
                }
                else
                {
                    // The view had been scrolled away from the caret, and a key
                    // moved it: back to the window nvim kept around its cursor,
                    // the last one the caret was seen in. EnsureVisible alone put
                    // the caret on the nearest edge of wherever the wheel went.
                    // No edge step then: the view is not at an edge of anything.
                    if (wasAway && ViewportSynchronizer.Instance?.ReturnToNvimWindow(view, toLine) == true)
                    {
                        fromLine = -1;
                    }

                    // Not while a smooth scroll is under way: it is headed for
                    // nvim's window, which always contains nvim's cursor, and
                    // an instant EnsureVisible mid-flight would yank the view
                    // to the caret and then back into the animation.
                    // An edge step glides (and retargets a running glide), so
                    // it runs either way; EnsureVisible only at rest.
                    if ((fromLine < 0 || !KeepScrollPadding(view, fromLine, toLine))
                        && !SmoothScroller.IsAnimating(view))
                    {
                        view.Caret.EnsureVisible();
                    }
                }
            }
            else if (_afterEdit && IsOffScreen(view, target)
                && VSNeo_ExtensionPackage.Session?.State.ViewportOwnedByVs == true)
            {
                ViewportSynchronizer.Instance?.RevealCaret(view, -1, toLine);
            }
            else if (_afterEdit && IsOffScreen(view, target))
            {
                // An edit that left the cursor where it was (x, r, .) with
                // the view scrolled away: come back, or it happens unseen.
                ViewportSynchronizer.Instance?.ReturnToNvimWindow(view, toLine);
                if (!SmoothScroller.IsAnimating(view))
                {
                    view.Caret.EnsureVisible();
                }
            }

            moveEnd = Perf.Now;

            // nvim still believes its cursor is inside the fold. Sending the
            // snapped position back is what lets one j cross the whole region:
            // the next motion continues from past it. Forced - the dedupe
            // cannot tell a correction apart from a repeat. Not a loop: the
            // echo reports the position the caret already holds, which the
            // equality check above absorbs. PushCaret refuses the command
            // line itself, so 'incsearch' is undisturbed.
            if (snapped)
            {
                PushCaret(target, force: true);
            }

            snapEnd = Perf.Now;

            // Contained deliberately. This runs on the dispatcher with nothing
            // above it to catch anything, so an arithmetic slip here does not
            // just lose the selection - it escapes into Visual Studio's message
            // loop. Losing a highlight is recoverable; taking the editor down
            // over one is not.
            try
            {
                ApplySelection(view, snapshot, target, mode, session);
            }
            catch (Exception ex)
            {
                Log.Write("could not draw the visual selection", ex);
                ResetSelection(view);
            }
        }
        finally
        {
            _applying = false;
        }

        long finished = Perf.Now;
        if (Perf.Ms(started, finished) >= Perf.SlowUiMs)
        {
            Log.Write("slow cursor detail: prep " + FormatMs(Perf.Ms(started, prepEnd))
                + " ms, caret " + FormatMs(Perf.Ms(prepEnd, moveEnd))
                + " ms, snap " + FormatMs(Perf.Ms(moveEnd, snapEnd))
                + " ms, selection " + FormatMs(Perf.Ms(snapEnd, finished)) + " ms");
        }
    }

    private static string FormatMs(double ms) =>
        ms.ToString("0.0", CultureInfo.InvariantCulture);

    /// <summary>
    /// If <paramref name="target"/> lies strictly inside a collapsed outlining
    /// region, snap it to the nearest visible edge in the direction of travel:
    /// just past the region when moving down, onto the fold's header line when
    /// moving up. Returns the target unchanged when there is no outlining
    /// manager, no collapsed region, or the position is already visible.
    /// </summary>
    private Microsoft.VisualStudio.Text.SnapshotPoint SnapOutOfCollapsedRegion(
        IWpfTextView view,
        Microsoft.VisualStudio.Text.SnapshotPoint target,
        out bool snapped)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        snapped = false;

        var outlining = _outliningManager;
        if (outlining == null)
        {
            return target;
        }

        bool movingDown = view.Caret.Position.BufferPosition <= target;

        // The motion's column, kept across the snap the way Vim keeps the
        // cursor column over a closed fold. Computed on the first snap:
        // with no collapsed region under the target (nearly every move)
        // the conversion below never runs.
        int byteColumn = -1;

        // The re-check skips nested or directly adjacent collapsed regions in
        // one motion. Four is a bound against a pathological layout, not a
        // real case.
        for (int guard = 0; guard < 4; guard++)
        {
            var line = target.GetContainingLine();
            Microsoft.VisualStudio.Text.SnapshotSpan? hidden = null;
            foreach (var region in outlining.GetCollapsedRegions(
                         new Microsoft.VisualStudio.Text.SnapshotSpan(target, line.End)))
            {
                // Strictly inside the hidden span: a caret on the fold header
                // or exactly on a boundary is visible already and stays put.
                var extent = region.Extent.GetSpan(target.Snapshot);
                if (extent.Start < target && target < extent.End)
                {
                    hidden = extent;
                    break;
                }
            }

            if (hidden == null)
            {
                return target;
            }

            if (byteColumn < 0)
            {
                var targetLine = target.GetContainingLine();
                byteColumn = ColumnMapper.CharToByte(
                    targetLine, target.Position - targetLine.Start.Position);
            }

            snapped = true;
            var extentSpan = hidden.Value;
            var landingLine = (movingDown ? extentSpan.End : extentSpan.Start).GetContainingLine();
            int column = ColumnMapper.ByteToChar(landingLine, byteColumn);
            if (column > landingLine.Length)
            {
                column = landingLine.Length;
            }

            target = landingLine.Start + column;

            // An extent that ends mid-line can leave the column-preserved
            // target inside the hidden span; land exactly on the boundary.
            if (extentSpan.Start < target && target < extentSpan.End)
            {
                target = movingDown ? extentSpan.End : extentSpan.Start;
            }
        }

        return target;
    }

    /// <summary>
    /// Reports every 25 motions rather than every one. If this reads in single
    /// milliseconds the hop is not the problem and the lag is elsewhere; if it
    /// reads in tens or hundreds, the UI thread is busy and the caret is queued
    /// behind whatever else Visual Studio is doing.
    /// </summary>
    private void RecordHopLatency()
    {
        long queued = Volatile.Read(ref _queuedTicks);
        if (queued == 0)
        {
            return;
        }

        double ms = (Clock.ElapsedTicks - queued)
                    * 1000.0 / System.Diagnostics.Stopwatch.Frequency;

        _totalMs += ms;
        if (ms > _maxMs)
        {
            _maxMs = ms;
        }

        if (++_samples < 25)
        {
            return;
        }

        Log.Write(string.Format(
            "cursor hop over {0} motions: avg {1:F1} ms, max {2:F1} ms",
            _samples, _totalMs / _samples, _maxMs));

        _samples = 0;
        _totalMs = 0;
        _maxMs = 0;
    }

    /// <summary>
    /// No laid-out line holds the position: scrolled out of the view. False
    /// when the layout cannot say - mid-layout, or right after an edit, when
    /// the lines are still on the older snapshot and the lookup throws (this
    /// runs from the mirror's drain). UI thread.
    /// </summary>
    internal static bool IsOffScreen(IWpfTextView view, Microsoft.VisualStudio.Text.SnapshotPoint point)
    {
        if (view.IsClosed || view.InLayout)
        {
            return false;
        }

        try
        {
            var lines = view.TextViewLines;
            if (lines == null || lines.Count == 0 || lines.FormattedSpan.Snapshot != point.Snapshot)
            {
                return false;
            }

            var line = lines.GetTextViewLineContainingBufferPosition(point);
            return line == null || line.VisibilityState == Microsoft.VisualStudio.Text.Formatting.VisibilityState.Hidden;
        }
        catch (InvalidOperationException) { return false; }
        catch (ArgumentException) { return false; }
    }

    /// <summary>
    /// The caret's half of a j/k step past the window edge, 'scrolloff'
    /// padding included; true when a glide took it (no EnsureVisible then -
    /// the glide's landing runs it).
    ///
    /// nvim's scroll report of the same push runs first, and when nvim
    /// scrolled, ViewportSynchronizer.HandleFollowScroll has already taken
    /// the step (or started the glide) - this then finds the padding on
    /// screen, or retargets the running glide. It does the step itself
    /// when nvim did not scroll: CodeLens makes the view hold fewer lines
    /// than nvim's window, and EnsureVisible alone stopped the caret at the
    /// bare edge with no padding. The row arithmetic is
    /// SmoothScroller.EdgeStep's, shared with the follow-scroll. Single
    /// steps only: a jump is nvim's to position. UI thread.
    /// </summary>
    private static bool KeepScrollPadding(IWpfTextView view, int fromLine, int toLine)
    {
        int step = toLine - fromLine;
        var state = VSNeo_ExtensionPackage.Session?.State;
        if (state == null || step == 0 || step < -2 || step > 2)
        {
            return false;
        }

        // The opt-in half-screen jump is the follow-scroll's to make; a
        // one-line glide here would keep every follow report swallowed.
        if (state.EdgeJump && state.Scrolloff == 0)
        {
            return false;
        }

        // Not under a wheel glide: nvim did not scroll for this step - it
        // moved its cursor into the window the wheel is headed for (the
        // 'scrolloff' rows of the noted landing, or a j mid-flick). An edge
        // step cancels the wheel, and the view stopped short of the topline
        // nvim had been told: a notch mostly eaten, a touchpad crawling.
        if (SmoothScroller.IsWheeling(view))
        {
            return false;
        }

        // Instant or nothing: false lets EnsureVisible still bring a long
        // line's caret column into view horizontally.
        return SmoothScroller.For(view).EdgeStep(toLine, state.Scrolloff, step > 0)
            == SmoothScroller.EdgeStepResult.Glide;
    }
}
