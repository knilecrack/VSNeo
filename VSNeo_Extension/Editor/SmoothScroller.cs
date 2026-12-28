using System;
using System.Windows;
using System.Windows.Media;
using Microsoft.VisualStudio.Text;
using Microsoft.VisualStudio.Text.Editor;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Neovide's scroll animation for the scrolls nvim asks for: &lt;C-d&gt;,
/// &lt;C-u&gt;, &lt;C-f&gt;, &lt;C-b&gt;, zz/zt/zb, &lt;C-e&gt;/&lt;C-y&gt; and the
/// far jumps (G, n) whose window move arrives as a topline report.
/// ViewportSynchronizer.ApplyScroll hands the target here instead of
/// jumping. Plain mouse-wheel notches glide too (SmoothWheelProcessor).
///
/// The position is a critically damped spring - the cursor trail's, one
/// dimension - measured in visual lines: lines of the visual snapshot, where
/// a collapsed outlining region is a single line. Buffer lines would stall
/// the animation on a fold's header while the spring crawled through its
/// hidden lines. Each frame shows the fractional position with
/// DisplayTextLineContainingBufferPosition and a negative pixel offset.
///
/// Neovide's far_lines rule keeps long jumps sane: past one screen, the
/// view first jumps to within far_lines of the target and only that last
/// stretch animates, so G in a 5000-line file is not a five-second ride.
///
/// Coexistence, which is most of this class's contract:
/// - ViewportSynchronizer does not capture layouts while this animates, so
///   nvim hears the final topline once, not every frame's.
/// - CursorSynchronizer skips Caret.EnsureVisible while this animates: nvim
///   keeps its cursor inside its window, which is where the animation ends,
///   and an instant EnsureVisible mid-flight would yank the view.
/// - Anything else scrolling the view (the scrollbar, a VS navigation) cancels
///   the animation instead of being fought: a frame that finds the view
///   somewhere it did not put it stops.
/// </summary>
internal sealed class SmoothScroller
{
    private readonly IWpfTextView _view;
    private double _position;    // visual lines, fractional
    private double _velocity;    // visual lines per second
    private int _target;         // visual line
    private double _length;      // seconds
    private double _lastShown = double.NaN;
    private bool _animating;
    private bool _rendering;
    private TimeSpan _lastFrame;
    private double _elapsed;     // seconds since the current target was set

    private SmoothScroller(IWpfTextView view)
    {
        _view = view;
        view.Closed += OnClosed;
    }

    /// <summary>The view's scroller, created on first use - nothing at view creation.</summary>
    public static SmoothScroller For(IWpfTextView view) =>
        view.Properties.GetOrCreateSingletonProperty(() => new SmoothScroller(view));

    /// <summary>True while an animated scroll is under way. Never creates a scroller.</summary>
    public static bool IsAnimating(ITextView view) =>
        view.Properties.TryGetProperty(typeof(SmoothScroller), out SmoothScroller s) && s._animating;

    /// <summary>True while the running glide is the mouse wheel's. Never creates a scroller.</summary>
    public static bool IsWheeling(ITextView view) =>
        view.Properties.TryGetProperty(typeof(SmoothScroller), out SmoothScroller s) && s._wheel;

    /// <summary>
    /// True while a scroll glide (not the wheel's) is headed for
    /// <paramref name="editLine"/> as its top line. UI thread.
    /// </summary>
    public bool IsHeadedFor(int editLine) => _animating && !_wheel && VisualLineOf(editLine) == _target;

    /// <summary>The buffer line a running glide will put on the top row; -1 with none, or the wheel's.</summary>
    public int TargetTopLine()
    {
        if (!_animating || _wheel)
        {
            return -1;
        }

        return EditPointOfVisualLine(_target)?.GetContainingLine().LineNumber ?? -1;
    }

    /// <summary>
    /// Animates the view so <paramref name="editLine"/> ends up as the top
    /// line. False when animation is off or pointless; the caller then
    /// scrolls instantly as before.
    /// </summary>
    public bool ScrollTo(int editLine)
    {
        if (_wheel)
        {
            Cancel();   // nvim scrolled (a key): its topline is exact, the wheel's rest is dropped
        }

        _ensureVisual = -1;   // nvim's scroll: its topline is exact
        _restRows = 0;        // re-measured at the next rest (resize, zoom, CodeLens)
        var state = VSNeo_ExtensionPackage.Session?.State;
        int ms = state?.ScrollAnimationMs ?? 0;
        if (ms <= 0 || !SystemParameters.ClientAreaAnimation)
        {
            return false;
        }

        // Software rendering repaints the whole editor on the CPU every
        // frame of a glide (and ships each frame over Remote Desktop).
        if (Infrastructure.RenderTier.ReduceEffects(_view.VisualElement))
        {
            return false;
        }

        if (_view.IsClosed || _view.InLayout)
        {
            return false;
        }

        if (!TryGetCurrentPosition(out double current))
        {
            return false;
        }

        int target = VisualLineOf(editLine);
        if (target < 0)
        {
            return false;
        }

        double delta = target - current;
        if (Math.Abs(delta) < 0.01)
        {
            return false;
        }

        // A new scroll mid-flight retargets and keeps the velocity; a fresh
        // one starts from rest wherever the view actually is.
        if (!_animating)
        {
            _position = current;
            _velocity = 0;
        }

        int rows = Math.Max(1, (int)(_view.ViewportHeight / Math.Max(1, _view.LineHeight)));
        int far = Math.Max(0, state!.ScrollFarLines);
        if (Math.Abs(target - _position) > rows)
        {
            // Neovide's far_lines: only the last stretch animates.
            _position = target - Math.Sign(delta) * Math.Min(Math.Abs(delta), far);
            _velocity = 0;
            if (far == 0)
            {
                Finish(target);
                return true;
            }
        }

        _target = target;
        _length = ms / 1000.0;
        _elapsed = 0;
        _animating = true;
        Show(_position);
        StartFrames();
        return true;
    }

    private bool _wheel;         // the running glide is the wheel's, in pixels
    private double _wheelLeft;   // pixels still to scroll, positive is down
    private int _wheelNoted = -1; // the topline nvim was last told this glide ends on
    private int _wheelCaret;     // where the caret was when this glide began

    /// <summary>
    /// A mouse-wheel scroll of <paramref name="rows"/> rows (positive is
    /// down), glided like Neovide's: each notch adds to the distance the
    /// spring still has to cover, so a flick gathers speed and settles
    /// instead of stepping. False when animation is off or VSNeo is disabled;
    /// Visual Studio then scrolls as it always did.
    ///
    /// In pixels, as Visual Studio's own wheel, not in visual lines like
    /// nvim's scrolls: a word-wrapped line or one with CodeLens above it is
    /// taller than a row, and counted as one it made a notch travel a
    /// variable distance and snap the extra height at the top edge.
    /// </summary>
    public bool Wheel(double rows)
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        int ms = VSNeo_ExtensionPackage.Session?.State?.ScrollAnimationMs ?? 0;
        if (ms <= 0 || !Infrastructure.VSNeoSettings.Enabled || !SystemParameters.ClientAreaAnimation
            || Infrastructure.RenderTier.ReduceEffects(_view.VisualElement)
            || _view.IsClosed || _view.InLayout)
        {
            return false;
        }

        // The hand on the wheel wins over a glide nvim asked for, and a
        // turn of the wheel drops what was left the other way.
        if (!_wheel || Math.Sign(rows) != Math.Sign(_wheelLeft))
        {
            Cancel();
            _wheel = true;
            _wheelCaret = _view.Caret.Position.BufferPosition.Position;
        }

        _wheelLeft += rows * _view.LineHeight;
        _length = ms / 1000.0;
        _elapsed = 0;
        _animating = true;
        StartFrames();
        NoteWheelTarget();
        return true;
    }

    /// <summary>
    /// Tells nvim where the wheel glide will land, now. The layout capture
    /// is off while a glide runs, so nvim heard of the scroll only when it
    /// landed, and a key pressed meanwhile (&lt;C-d&gt;, zz, M) acted on the
    /// window from before it - the view flew back. An estimate in rows; the
    /// landing's capture corrects it. Not with word wrap, where rows are
    /// not lines.
    /// </summary>
    private void NoteWheelTarget()
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        if (_view.Options.GetOptionValue(DefaultTextViewOptions.WordWrapStyleId) != WordWrapStyles.None
            || !TryGetCurrentPosition(out double current))
        {
            return;
        }

        var point = EditPointOfVisualLine(
            (int)Math.Round(current + _wheelLeft / Math.Max(1, _view.LineHeight)));
        if (point == null)
        {
            return;
        }

        int top = point.Value.GetContainingLine().LineNumber;
        if (top != _wheelNoted)
        {
            _wheelNoted = top;
            ViewportSynchronizer.Instance?.NoteWheelTarget(_view, top);
        }
    }

    private void WheelFrame(double dt)
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        // The same critically damped spring, on the distance left.
        double omega = 4.0 / _length;
        double x = _wheelLeft;
        double b = _velocity + omega * x;
        double decay = Math.Exp(-omega * dt);
        double next = (x + b * dt) * decay;
        _velocity = (b - omega * (x + b * dt)) * decay;
        _elapsed += dt;

        double rowHeight = Math.Max(1, _view.LineHeight);
        bool done = (Math.Abs(next) < 0.1 * rowHeight && Math.Abs(_velocity) < 2 * rowHeight)
            || _elapsed >= 2 * _length;
        if (done)
        {
            // _animating drops first, so ViewportSynchronizer captures the
            // landing; asked for outright, since a last step of nothing
            // lays nothing out.
            Cancel();
            _view.ViewScroller.ScrollViewportVerticallyByPixels(-x);

            // A key moved the caret during the glide (KeepScrollPadding and
            // EnsureVisible both stand aside then): nvim placed it in the
            // window it was told of, but the view can hold fewer rows than
            // that (CodeLens), and the caret was left under the last one.
            // A caret the wheel merely scrolled away from stays where it is.
            // Not in visual mode: the caret is parked at the selection's end.
            if (_view.Caret.Position.BufferPosition.Position != _wheelCaret
                && VSNeo_ExtensionPackage.Session?.State?.Mode != Nvim.VimMode.Visual)
            {
                _view.Caret.EnsureVisible();
            }

            ViewportSynchronizer.Instance?.WheelLanded(_view);
            return;
        }

        _wheelLeft = next;
        _view.ViewScroller.ScrollViewportVerticallyByPixels(next - x);
    }

    private int _restRows;       // full rows on screen, measured while at rest
    private int _ensureVisual = -1; // visual line an edge glide must leave on screen
    private bool _ensureBelow;

    /// <summary>What <see cref="EdgeStep"/> did.</summary>
    public enum EdgeStepResult
    {
        /// <summary>The padded edge line is already on screen; nothing moved.</summary>
        None,

        /// <summary>Scrolled at once (animation off): the layout is current.</summary>
        Instant,

        /// <summary>A glide is under way (started or retargeted).</summary>
        Glide,
    }

    /// <summary>
    /// A j/k step past the window edge: scrolls just far enough that the
    /// cursor line plus <paramref name="padding"/> rows ('scrolloff') is on
    /// screen at the bottom (<paramref name="below"/>) or top edge. With
    /// vsneo_scroll_edge_animation_length set it glides (Neovide), measured
    /// against the running glide's target, so a held key retargets the same
    /// spring instead of restarting it; otherwise it scrolls at once.
    ///
    /// Everything is in rows (visual lines: a collapsed region is one), never
    /// buffer lines, and the rows that fit are counted from fully visible
    /// laid-out lines, never ViewportHeight / LineHeight: CodeLens makes them
    /// fewer, and a padding of half the computed height parked the caret off
    /// centre. The padding is capped at half of the counted rows, as nvim
    /// caps scrolloff at half its window. ponytail: wrapped lines count as
    /// one row each; VS word wrap with a large scrolloff can mis-place.
    /// UI thread.
    /// </summary>
    public EdgeStepResult EdgeStep(int cursorLine, int padding, bool below)
    {
        // A wheel glide stopped here leaves the view at a pixel offset: at
        // rest, but with a row cut off at each end.
        bool offGrid = _wheel;
        if (_wheel)
        {
            // Only the follow-scroll gets here under a wheel glide (nvim
            // scrolled for a key; KeepScrollPadding stands aside): nvim's
            // topline is exact, the wheel's rest is dropped. The caller sends
            // the view's topline when no step follows.
            Cancel();
        }

        var lines = _view.TextViewLines;
        if (_view.IsClosed || _view.InLayout || lines == null || lines.Count == 0
            || lines.FormattedSpan.Snapshot != _view.TextSnapshot
            || !TryGetCurrentPosition(out double current))
        {
            return EdgeStepResult.None;
        }

        // Mid-glide the layout is fractional and shows a row less; the rows
        // that fit come from the last layout at rest. Fully visible lines
        // only, at both ends: after a scroll to the bottom edge the first
        // line is cut off, and counting it made the glide land a line short.
        // ScrollTo forgets the count, and a step during its glide must not
        // measure that fractional layout either (a row short: after <C-b>,
        // a j landed the view a line past nvim's window).
        // ponytail: viewport / line height until the next rest; CodeLens
        // rows make it a row generous for that one glide.
        int restFirst = -1;
        int rows = _restRows > 0
            ? _restRows
            : Math.Max(1, (int)(_view.ViewportHeight / Math.Max(1, _view.LineHeight)));
        if (!_animating)
        {
            int last = -1;
            for (int i = 0; i < lines.Count; i++)
            {
                if (lines[i].VisibilityState == Microsoft.VisualStudio.Text.Formatting.VisibilityState.FullyVisible)
                {
                    int visual = VisualLineOfPoint(lines[i].Start);
                    if (restFirst < 0)
                    {
                        restFirst = visual;
                    }

                    last = visual;
                }
            }

            if (restFirst < 0 || last < restFirst)
            {
                return EdgeStepResult.None;
            }

            // Not from a wheel glide stopped mid-flight: that layout counts
            // a row short too, and the j that stopped it landed the view a
            // line past nvim's window. The last count at rest stands.
            if (!offGrid)
            {
                rows = _restRows = last - restFirst + 1;
            }
        }

        int cursor = VisualLineOf(cursorLine);
        if (cursor < 0)
        {
            return EdgeStepResult.None;
        }

        int pad = Math.Max(0, Math.Min(padding, (rows - 1) / 2));
        int maxVisual = Math.Max(0, _view.VisualSnapshot.LineCount - 1);
        int edge = below ? Math.Min(maxVisual, cursor + pad) : Math.Max(0, cursor - pad);

        // The top the edge is measured from: the glide's target while one
        // runs, else the first fully visible row - not the rounded position,
        // which counted a top line under half cut off as on screen and left
        // a k onto it clipped.
        int top = _animating ? _target : restFirst;
        int wanted = below ? Math.Max(top, edge - rows + 1) : Math.Min(top, edge);
        if (wanted == top)
        {
            return _animating ? EdgeStepResult.Glide : EdgeStepResult.None;
        }

        var state = VSNeo_ExtensionPackage.Session?.State;
        int ms = state?.ScrollEdgeAnimationMs ?? 0;
        bool animate = ms > 0 && SystemParameters.ClientAreaAnimation
            && !Infrastructure.RenderTier.ReduceEffects(_view.VisualElement);
        if (!animate)
        {
            Cancel();
            var point = EditPointOfVisualLine(edge);
            if (point == null)
            {
                return EdgeStepResult.None;
            }

            _view.DisplayTextLineContainingBufferPosition(
                point.Value, 0.0, below ? ViewRelativePosition.Bottom : ViewRelativePosition.Top);
            return EdgeStepResult.Instant;
        }

        if (!_animating)
        {
            _position = current;
            _velocity = 0;
            // What the view shows now: a _lastShown left over from an
            // interrupted glide made the first frame read "someone else
            // scrolled" and cancel, every edge glide after it.
            _lastShown = current;
        }

        _ensureVisual = edge;
        _ensureBelow = below;
        _target = wanted;
        _length = ms / 1000.0;
        _elapsed = 0;
        _animating = true;

        // A spring chasing a held key trails it by about half its length -
        // over a line at key-repeat rate - and the caret, which sits on the
        // text, left the screen with it. Neovide draws its cursor on the
        // grid, never off it. Here the glide may trail by the padding plus
        // half a row, so the cursor line is always at least half on screen.
        // ponytail: a fixed half row; make it an option if it reads as a stutter.
        double maxLag = pad + 0.5;
        if (Math.Abs(_target - _position) > maxLag)
        {
            _position = _target - Math.Sign(_target - _position) * maxLag;
            Show(_position);
        }

        StartFrames();
        return EdgeStepResult.Glide;
    }

    /// <summary>Stops where it is. The view stays put; nothing snaps.</summary>
    public void Cancel()
    {
        _animating = false;
        _velocity = 0;
        _ensureVisual = -1;
        _lastShown = double.NaN;
        _wheel = false;
        _wheelLeft = 0;
        _wheelNoted = -1;
        StopFrames();
    }

    private void StartFrames()
    {
        if (_rendering)
        {
            return;
        }

        _rendering = true;
        _lastFrame = TimeSpan.Zero;
        CompositionTarget.Rendering += OnFrame;
    }

    private void StopFrames()
    {
        if (!_rendering)
        {
            return;
        }

        _rendering = false;
        CompositionTarget.Rendering -= OnFrame;
    }

    private void OnFrame(object sender, EventArgs e)
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        using var perf = Infrastructure.Perf.Time("SmoothScroller.OnFrame");
        try
        {
            Frame(e as RenderingEventArgs);
        }
        catch (Exception ex)
        {
            // A throwing frame would throw sixty times a second; land the
            // scroll where nvim wanted it and stop.
            Infrastructure.Log.Write("smooth scroll frame failed", ex);
            bool wheel = _wheel;
            int target = _target;
            Cancel();
            if (wheel)
            {
                return;   // no line to land on: the view stays where the wheel got it
            }

            try
            { Finish(target); }
            catch { /* the view is going away */ }
        }
    }

    private void Frame(RenderingEventArgs? args)
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        if (!_animating || _view.IsClosed)
        { Cancel(); return; }

        if (_view.InLayout)
        {
            return;
        }

        double dt = 1.0 / 60;
        if (args != null)
        {
            if (args.RenderingTime == _lastFrame)
            {
                return;
            }

            if (_lastFrame != TimeSpan.Zero)
            {
                dt = (args.RenderingTime - _lastFrame).TotalSeconds;
            }

            _lastFrame = args.RenderingTime;
        }

        if (dt <= 0)
        {
            return;
        }

        if (dt > 1.0 / 30)
        {
            dt = 1.0 / 30;
        }

        if (_wheel)
        {
            WheelFrame(dt);
            return;
        }

        // Someone else scrolled (the scrollbar, a VS navigation): give way.
        if (TryGetCurrentPosition(out double actual) && !double.IsNaN(_lastShown)
            && Math.Abs(actual - _lastShown) > 0.75)
        {
            Cancel();
            return;
        }

        if (_ensureVisual < 0)
        {
            AimPastCaret();
        }

        // Critically damped spring, solved exactly for the step.
        double omega = 4.0 / _length;
        double x = _position - _target;
        double b = _velocity + omega * x;
        double decay = Math.Exp(-omega * dt);
        double nextX = (x + b * dt) * decay;
        _velocity = (b - omega * (x + b * dt)) * decay;
        _position = _target + nextX;

        // The spring covers ~90% of the way in its length and then crawls:
        // done within a tenth of a line (a couple of pixels, invisible), or
        // at twice the length regardless. Until it finishes, nvim's final
        // topline is held back (ViewportSynchronizer skips capture), so the
        // tail must not linger.
        _elapsed += dt;
        if ((Math.Abs(nextX) < 0.1 && Math.Abs(_velocity) < 2) || _elapsed >= 2 * _length)
        {
            Finish(_target);
            return;
        }

        Show(_position);
    }

    /// <summary>
    /// Lands exactly on the target line. _animating drops first, so the
    /// layout this causes is captured by ViewportSynchronizer like any other.
    /// </summary>
    private void Finish(int target)
    {
        _animating = false;
        _velocity = 0;
        StopFrames();
        Show(target);
        _lastShown = double.NaN;

        // An edge glide's target is counted in rows, and a taller line
        // (CodeLens) or a miscount leaves the line it was for just off
        // screen. Land it exactly, as the instant path does.
        int ensure = _ensureVisual;
        _ensureVisual = -1;
        var point = ensure >= 0 ? EditPointOfVisualLine(ensure) : null;
        if (point != null)
        {
            var line = _view.TextViewLines?.GetTextViewLineContainingBufferPosition(point.Value);
            if (line == null || line.VisibilityState != Microsoft.VisualStudio.Text.Formatting.VisibilityState.FullyVisible)
            {
                _view.DisplayTextLineContainingBufferPosition(
                    point.Value, 0.0, _ensureBelow ? ViewRelativePosition.Bottom : ViewRelativePosition.Top);
            }

            // The edge path skipped EnsureVisible while it glided: a caret
            // column past the right edge, or a bigger motion (}) made
            // mid-glide, is brought into view now that it has landed.
            // Not in visual mode: the caret is parked at the selection's
            // end there (linewise V: the line after it), not on nvim's
            // cursor, and the view jumped to the far end of a tall selection.
            if (VSNeo_ExtensionPackage.Session?.State?.Mode != Nvim.VimMode.Visual)
            {
                _view.Caret.EnsureVisible();
            }
        }
        else if (VSNeo_ExtensionPackage.Session?.State?.Mode != Nvim.VimMode.Visual
            && NvimCursorPoint() is SnapshotPoint cursor && !LineFullyVisible(cursor))
        {
            // nvim's own scroll (G, <C-d>) lands on nvim's topline, and
            // nvim's window always holds its cursor - but the view can hold
            // fewer rows than that window (CodeLens), and EnsureVisible stood
            // aside for the glide: G left the last lines, the caret with
            // them, under the bottom edge. nvim's cursor, not the caret: the
            // caret update of the same push lands after this (a far jump
            // with no animation finishes inside ApplyScroll), and with
            // vsneo_wheel_moves_cursor the caret is left off screen on
            // purpose - either way the view went back to where it was.
            // The caret brings its column into view too; a bare line is
            // revealed at nvim's column, never dragged back to column 0.
            if (_view.Caret.Position.BufferPosition.GetContainingLine().LineNumber
                == cursor.GetContainingLine().LineNumber)
            {
                _view.Caret.EnsureVisible();
            }
            else
            {
                _view.ViewScroller.EnsureSpanVisible(new SnapshotSpan(cursor, 0));
            }
        }
    }

    /// <summary>
    /// nvim's own scroll (G, <C-d>) glides to nvim's topline, and nvim's
    /// window holds its cursor - but the view can hold fewer rows than that
    /// window (CodeLens), which left the cursor under the bottom edge and a
    /// correction at the landing: a bump. Once the target line is laid out,
    /// the rows that will fit below it are known in pixels, and the target
    /// moves down by what is missing while the glide is still under way.
    /// Lines yet to come on screen are taken at the plain line height; one
    /// with a CodeLens row is caught on a later frame, or at the landing.
    /// </summary>
    private void AimPastCaret()
    {
        var state = VSNeo_ExtensionPackage.Session?.State;
        if (state == null || state.Mode == Nvim.VimMode.Visual)
        {
            return;
        }

        try
        {
            var lines = _view.TextViewLines;
            var targetPoint = EditPointOfVisualLine(_target);
            if (lines == null || lines.Count == 0 || targetPoint == null
                || NvimCursorPoint() is not SnapshotPoint caret
                || lines.FormattedSpan.Snapshot != caret.Snapshot)
            {
                return;
            }

            var targetLine = lines.GetTextViewLineContainingBufferPosition(targetPoint.Value);
            if (targetLine == null)
            {
                return;   // not on screen yet
            }

            // The view's bottom edge once the target line is its top.
            double bottom = targetLine.Top + _view.ViewportHeight;
            int lastFull = -1;
            double laidOutTo = targetLine.Top;
            for (int i = 0; i < lines.Count; i++)
            {
                if (lines[i].Top < targetLine.Top)
                {
                    continue;
                }

                if (lines[i].Bottom <= bottom + 0.5)
                {
                    lastFull = VisualLineOfPoint(lines[i].Start);
                }

                laidOutTo = Math.Max(laidOutTo, lines[i].Bottom);
            }

            if (lastFull < 0)
            {
                return;
            }

            double rowHeight = Math.Max(1, _view.LineHeight);
            if (laidOutTo < bottom)
            {
                lastFull += (int)Math.Floor((bottom - laidOutTo + 0.5) / rowHeight);
            }

            int maxVisual = Math.Max(0, _view.VisualSnapshot.LineCount - 1);
            int caretVisual = VisualLineOfPoint(caret);
            if (caretVisual < _target)
            {
                return;   // above the target: not this side's to fix
            }

            // 'scrolloff' as nvim applies it: never more than half the rows
            // that fit (scrolloff=999 keeps the cursor centred, it does not
            // ask for 999 rows below it).
            int pad = Math.Max(0, Math.Min(state.Scrolloff, (lastFull - _target) / 2));
            int wanted = Math.Min(maxVisual, caretVisual + pad);
            if (wanted > lastFull)
            {
                _target = Math.Min(maxVisual, _target + (wanted - lastFull));
            }
        }
        catch (InvalidOperationException) { }
        catch (ArgumentException) { }
    }

    /// <summary>
    /// nvim's cursor line in this view's snapshot, as the hub last heard it:
    /// ahead of the caret, which the same push moves only after its scroll.
    /// </summary>
    private SnapshotPoint? NvimCursorPoint()
    {
        // Only for the view nvim's window is showing: a glide still running
        // in a split that was just left (<C-w>l, Ctrl+Tab) would aim at the
        // other document's line number.
        var state = VSNeo_ExtensionPackage.Session?.State;
        var snapshot = _view.TextSnapshot;
        if (state == null || snapshot == null || !_view.HasAggregateFocus
            || TextViewCreationListener.SwitchingNvimBuffer
            || state.CursorLine < 0 || state.CursorLine >= snapshot.LineCount)
        {
            return null;
        }

        var line = snapshot.GetLineFromLineNumber(state.CursorLine);
        int column = Infrastructure.ColumnMapper.ByteToChar(line, Math.Max(0, state.CursorColumnByte));
        return line.Start + Math.Max(0, Math.Min(column, line.Length));
    }

    // False only when the layout says so: unreadable mid-layout counts as
    // visible, so nothing scrolls on a guess.
    private bool LineFullyVisible(SnapshotPoint point)
    {
        try
        {
            var lines = _view.TextViewLines;
            if (_view.InLayout || lines == null || lines.Count == 0 || lines.FormattedSpan.Snapshot != point.Snapshot)
            {
                return true;
            }

            var line = lines.GetTextViewLineContainingBufferPosition(point);
            return line != null
                && line.VisibilityState == Microsoft.VisualStudio.Text.Formatting.VisibilityState.FullyVisible;
        }
        catch (InvalidOperationException) { return true; }
        catch (ArgumentException) { return true; }
    }

    private void Show(double position)
    {
        var visual = _view.VisualSnapshot;
        int maxLine = Math.Max(0, visual.LineCount - 1);
        if (position < 0)
        {
            position = 0;
        }

        if (position > maxLine)
        {
            position = maxLine;
        }

        int line = (int)Math.Floor(position);
        double fraction = position - line;

        var point = EditPointOfVisualLine(line);
        if (point == null)
        {
            return;
        }

        // Negative distance: the line's top sits that far above the view's
        // top edge - a fractional scroll position.
        _view.DisplayTextLineContainingBufferPosition(
            point.Value, -fraction * _view.LineHeight, ViewRelativePosition.Top);
        _lastShown = position;
    }

    /// <summary>
    /// Where the view is now, in visual lines: the first visible line plus
    /// how far it is scrolled past its top.
    /// </summary>
    private bool TryGetCurrentPosition(out double position)
    {
        position = 0;
        var lines = _view.TextViewLines;
        if (lines == null || lines.Count == 0)
        {
            return false;
        }

        var first = lines.FirstVisibleLine;
        int visualLine = VisualLineOfPoint(first.Start);
        if (visualLine < 0)
        {
            return false;
        }

        double fraction = first.Height > 0 ? (_view.ViewportTop - first.Top) / first.Height : 0;
        if (fraction < 0)
        {
            fraction = 0;
        }

        if (fraction > 1)
        {
            fraction = 1;
        }

        position = visualLine + fraction;
        return true;
    }

    private int VisualLineOf(int editLine)
    {
        var snapshot = _view.TextSnapshot;
        if (editLine < 0)
        {
            editLine = 0;
        }

        if (editLine >= snapshot.LineCount)
        {
            editLine = snapshot.LineCount - 1;
        }

        return VisualLineOfPoint(snapshot.GetLineFromLineNumber(editLine).Start);
    }

    private int VisualLineOfPoint(SnapshotPoint point)
    {
        // A point hidden inside a collapsed region maps to the region's
        // header, which is the line on screen.
        var visual = _view.BufferGraph.MapUpToSnapshot(
            point, PointTrackingMode.Negative, PositionAffinity.Predecessor, _view.VisualSnapshot);
        if (visual == null)
        {
            return -1;
        }

        return _view.VisualSnapshot.GetLineNumberFromPosition(visual.Value.Position);
    }

    private SnapshotPoint? EditPointOfVisualLine(int visualLine)
    {
        var visual = _view.VisualSnapshot;
        if (visualLine < 0)
        {
            visualLine = 0;
        }

        if (visualLine >= visual.LineCount)
        {
            visualLine = visual.LineCount - 1;
        }

        var start = visual.GetLineFromLineNumber(visualLine).Start;
        return _view.BufferGraph.MapDownToSnapshot(
            start, PointTrackingMode.Negative, _view.TextSnapshot, PositionAffinity.Successor);
    }

    private void OnClosed(object sender, EventArgs e)
    {
        Cancel();
        _view.Closed -= OnClosed;
    }
}
