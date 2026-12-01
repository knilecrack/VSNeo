using System;
using System.ComponentModel.Composition;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.VisualStudio.Text;
using Microsoft.VisualStudio.Text.Editor;
using Microsoft.VisualStudio.Utilities;
using VSNeo_Extension.Infrastructure;
using VSNeo_Extension.Nvim;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Draws overlay labels pushed by Lua: flash-style jump letters, and
/// anything else an overlay interaction wants to float over the text.
///
/// This is deliberately a renderer. The behavior - collecting a pattern,
/// choosing matches, assigning labels - lives in the companion (see
/// vsneo.jump in vsneo.lua), because nvim is the brain and because users
/// can then rebind or replace it from ~/.vsneorc. One thing it does decide,
/// because only a view knows it: a prompt whose document gave way to
/// another one, or closed, is cancelled (see OnGotFocus).
/// nvim 0.12 has no UI event that reports extmarks, so plugins like
/// flash.nvim cannot draw here themselves; this layer is what Lua gets
/// instead.
/// </summary>
[Export(typeof(IWpfTextViewCreationListener))]
[ContentType("text")]
[TextViewRole(PredefinedTextViewRoles.Document)]
internal sealed class OverlayLabelsAdornmentProvider : IWpfTextViewCreationListener
{
    [Export(typeof(AdornmentLayerDefinition))]
    [Name("VSNeoOverlayLabels")]
    // Under the cursor layers, as the beacon is: the backdrop is a wash over
    // the text and must not dim the caret or VSNeo's own cursor with it.
    [Order(After = PredefinedAdornmentLayers.Text, Before = "VSNeoCursorTrail")]
    [TextViewRole(PredefinedTextViewRoles.Document)]
    // MEF populates this through the Export above; nothing in code assigns it.
    internal AdornmentLayerDefinition _layerDefinition = null!;

    public void TextViewCreated(IWpfTextView textView)
    {
        textView.Properties.GetOrCreateSingletonProperty(
            () => new OverlayLabelsAdornment(textView));
    }
}

internal sealed class OverlayLabelsAdornment
{
    private const string LayerName = "VSNeoOverlayLabels";

    private readonly IAdornmentLayer _layer;
    private readonly IWpfTextView _view;
    // Assigned by BuildBrushes(), which the constructor calls; the compiler
    // cannot see through the method call.
    private Brush _labelBrush = null!;
    private Brush _matchBrush = null!;
    private bool _disposed;

    // Hub events reach every open view on the RPC read thread; only the
    // focused one draws labels. Tracked so unfocused views bail before
    // paying a dispatcher hop per overlay update. volatile: read on the
    // RPC thread.
    private volatile bool _focused;

    public OverlayLabelsAdornment(IWpfTextView view)
    {
        _view = view;
        _layer = view.GetAdornmentLayer(LayerName);
        _focused = view.HasAggregateFocus;

        BuildBrushes();
        Subscribe();
        VSNeoSettings.Changed += OnSettingsChanged;
        view.GotAggregateFocus += OnGotFocus;
        view.LostAggregateFocus += OnLostFocus;
        view.Closed += OnClosed;
    }

    /// <summary>
    /// Same sources as the search adornment: the label takes CurSearch /
    /// IncSearch, so ':hi CurSearch guibg=...' in ~/.vsneorc themes it.
    /// </summary>
    private void BuildBrushes()
    {
        var state = VSNeo_ExtensionPackage.Session?.State;
        int rgb = state == null ? -1 : state.CurrentMatchColor;
        _labelBrush = Frozen(rgb >= 0
            ? Color.FromArgb(0xFF, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb)
            : Color.FromArgb(0xFF, 0xFF, 0x9E, 0x40));
        _matchBrush = Frozen(Color.FromArgb(0x40, 0xFF, 0xD7, 0x00));
    }

    private static Brush Frozen(Color color)
    {
        var brush = new SolidColorBrush(color);
        brush.Freeze();
        return brush;
    }

    // Null until Subscribe() finds a live session; checked at every use.
    private NvimStateHub? _subscribedTo;
    private int _readyHooked;

    private void Subscribe()
    {
        // Posted from the ready broadcast: the view can close before the
        // post runs, and subscribing then held it for the whole session.
        if (_disposed)
        {
            return;
        }

        var session = VSNeo_ExtensionPackage.Session;
        if (session == null)
        {
            // Created with the startup document, before the package loaded:
            // wait for the ready broadcast rather than staying deaf.
            if (Interlocked.Exchange(ref _readyHooked, 1) == 0)
            {
                VSNeo_ExtensionPackage.SessionReadyChanged += OnSessionReady;
            }

            return;
        }

        if (ReferenceEquals(_subscribedTo, session.State))
        {
            return;
        }

        if (_subscribedTo != null)
        {
            _subscribedTo.OverlayLabelsChanged -= OnLabelsChanged;
            _subscribedTo.HighlightsChanged -= OnHighlightsChanged;
        }

        session.State.OverlayLabelsChanged += OnLabelsChanged;
        session.State.HighlightsChanged += OnHighlightsChanged;
        _subscribedTo = session.State;
    }

    private void OnSessionReady(bool ready)
    {
        if (!ready)
        {
            return;
        }

        var dispatcher = _view.VisualElement.Dispatcher;
        if (dispatcher == null)
        {
            return;
        }

#pragma warning disable VSTHRD001
        _ = dispatcher.BeginInvoke(
            System.Windows.Threading.DispatcherPriority.Input,
            new Action(() =>
            {
                BuildBrushes();
                Subscribe();
                Redraw();
            }));
#pragma warning restore VSTHRD001
    }

    private void OnLabelsChanged() => BeginRedraw();

    private void OnHighlightsChanged()
    {
        BuildBrushes();
        BeginRedraw();
    }

    // The view a label prompt was left open in when it lost focus. UI thread
    // only. A prompt is one document's: its labels are positions in that
    // text. Left open across a Ctrl+Tab, the next view to take focus drew
    // them over its own lines, and a label pressed there jumped to an
    // unrelated place.
    private static OverlayLabelsAdornment? s_promptOwner;

    // Runs on the UI thread (view focus events). Focus loss clears the
    // labels; focus gain draws the current set, if an overlay is active and
    // this view's own - another view taking focus cancels the prompt instead.
    // Coming back to the same view keeps it: Alt+Tab away and back, or a
    // click into a tool window, must not turn the pattern typed next into
    // normal-mode commands.
    // The flag is set from the event itself, not re-read from
    // HasAggregateFocus: that property is not reliable inside the events,
    // and a stale false there silenced the labels for good.
    private void OnGotFocus(object sender, EventArgs e)
    {
        _focused = true;

        var owner = s_promptOwner;
        s_promptOwner = null;
        if (owner != null && !ReferenceEquals(owner, this))
        {
            CancelPrompt();
        }

        Redraw();
    }

    private void OnLostFocus(object sender, EventArgs e)
    {
        _focused = false;

        var session = VSNeo_ExtensionPackage.Session;
        if (session != null && session.IsReady && session.State.OverlayActive)
        {
            s_promptOwner = this;
        }

        Redraw();
    }

    /// <summary>
    /// Ends the open prompt as Escape does. The paint goes at once; the
    /// overlay itself stays active until nvim reports the close.
    /// </summary>
    private static void CancelPrompt()
    {
        var session = VSNeo_ExtensionPackage.Session;
        if (session != null && session.IsReady && session.State.OverlayActive)
        {
            session.State.DropOverlayPaint();
            session.Input("<Esc>");
        }
    }

    private void BeginRedraw()
    {
        // Unfocused views draw nothing; the focus handler repaints on the
        // way back in.
        if (!_focused)
        {
            return;
        }

        var dispatcher = _view.VisualElement.Dispatcher;
        if (dispatcher == null)
        {
            return;
        }

#pragma warning disable VSTHRD001
        _ = dispatcher.BeginInvoke(
            System.Windows.Threading.DispatcherPriority.Input,
            new Action(Redraw));
#pragma warning restore VSTHRD001
    }

    private void Redraw()
    {
        using var perf = Perf.Time("OverlayLabelsAdornment.Redraw");
        if (_disposed)
        {
            return;
        }

        try
        {
            _layer.RemoveAllAdornments();
            if (!VSNeoSettings.Enabled)
            {
                return;
            }

            var session = VSNeo_ExtensionPackage.Session;
            var labels = session?.State.OverlayLabels;
            var backdrop = session?.State.OverlayBackdrop;
            if (labels == null || (labels.Count == 0 && backdrop == null) || !_focused)
            {
                return;
            }

            var snapshot = _view.TextSnapshot;
            if (snapshot == null || snapshot.LineCount == 0)
            {
                return;
            }

            var lines = _view.TextViewLines;
            if (lines == null || lines.Count == 0)
            {
                return;
            }

            // First, so the match marks and labels added below draw over it.
            if (backdrop != null)
            {
                DrawBackdrop(backdrop, snapshot, lines);
            }

            double fontSize;
            try
            { fontSize = _view.FormattedLineSource?.DefaultTextProperties.FontHintingEmSize ?? 13; }
            catch { fontSize = 13; }

            foreach (var label in labels)
            {
                if (label.Line < 0 || label.Line >= snapshot.LineCount)
                {
                    continue;
                }

                var line = snapshot.GetLineFromLineNumber(label.Line);

                int startCol = ColumnMapper.ByteToChar(line, label.StartByte);
                int endCol = ColumnMapper.ByteToChar(line, label.EndByte);
                if (startCol > line.Length)
                {
                    startCol = line.Length;
                }

                if (endCol > line.Length)
                {
                    endCol = line.Length;
                }

                if (endCol <= startCol)
                {
                    endCol = Math.Min(startCol + 1, line.Length);
                }

                if (startCol >= line.Length && line.Length > 0)
                {
                    startCol = line.Length - 1;
                }

                if (endCol <= startCol)
                {
                    continue;
                }

                var span = new SnapshotSpan(line.Start + startCol, line.Start + endCol);

                Geometry geometry;
                try
                { geometry = lines.GetMarkerGeometry(span); }
                catch (Exception)
                {
                    // GetMarkerGeometry throws while the view is mid-layout.
                    continue;
                }

                if (geometry == null)
                {
                    continue;
                }

                var image = new Image
                {
                    Source = new DrawingImage(new GeometryDrawing(_matchBrush, null, geometry)),
                    Width = geometry.Bounds.Width,
                    Height = geometry.Bounds.Height,
                };
                Canvas.SetLeft(image, geometry.Bounds.Left);
                Canvas.SetTop(image, geometry.Bounds.Top);
                _layer.AddAdornment(
                    AdornmentPositioningBehavior.ViewportRelative, span, null, image, null);

                if (string.IsNullOrEmpty(label.Text))
                {
                    continue;
                }

                var box = new Border
                {
                    Background = _labelBrush,
                    CornerRadius = new CornerRadius(2),
                    Padding = new Thickness(1, 0, 1, 0),
                    Child = new TextBlock
                    {
                        Text = label.Text,
                        Foreground = Brushes.Black,
                        FontWeight = FontWeights.Bold,
                        FontSize = fontSize,
                    },
                };
                Canvas.SetLeft(box, geometry.Bounds.Left);
                Canvas.SetTop(box, geometry.Bounds.Top);
                _layer.AddAdornment(
                    AdornmentPositioningBehavior.ViewportRelative, span, null, box, null);
            }
        }
        catch (Exception ex)
        {
            // An adornment must never take the editor down with it.
            Log.Write("overlay label redraw failed", ex);
        }
    }

    // How far the dimmed text fades toward the editor background. Text colors
    // are Visual Studio's (classification), so the backdrop cannot recolor it
    // as flash.nvim does; a wash of the background color over it reads the same.
    private const byte BackdropAlpha = 0xA0;

    /// <summary>
    /// The wash over [start, end): the rest of the start line, the whole lines
    /// between, and the end line up to the end column. A range that begins or
    /// ends off screen runs to that edge of the viewport.
    /// </summary>
    private void DrawBackdrop(
        OverlayBackdrop range, ITextSnapshot snapshot,
        IWpfTextViewLineCollection lines)
    {
        int startLineNo = Math.Max(0, Math.Min(range.StartLine, snapshot.LineCount - 1));
        int endLineNo = Math.Max(startLineNo, Math.Min(range.EndLine, snapshot.LineCount - 1));
        var startLine = snapshot.GetLineFromLineNumber(startLineNo);
        var endLine = snapshot.GetLineFromLineNumber(endLineNo);
        var start = startLine.Start + Math.Min(ColumnMapper.ByteToChar(startLine, range.StartByte), startLine.Length);
        var end = range.EndByte < 0
            ? endLine.End
            : endLine.Start + Math.Min(ColumnMapper.ByteToChar(endLine, range.EndByte), endLine.Length);

        double left = _view.ViewportLeft, right = _view.ViewportRight;
        double top = _view.ViewportTop, bottom = _view.ViewportBottom;

        // Null when the position has no laid-out line: scrolled out or folded.
        var first = lines.GetTextViewLineContainingBufferPosition(start);
        var last = lines.GetTextViewLineContainingBufferPosition(end);
        if (first == null && start > lines.LastVisibleLine.End)
        {
            return;
        }

        if (last == null && end < lines.FirstVisibleLine.Start)
        {
            return;
        }

        var geometry = new GeometryGroup { FillRule = FillRule.Nonzero };
        void Add(double x1, double y1, double x2, double y2)
        {
            if (x2 > x1 && y2 > y1)
            {
                geometry.Children.Add(new RectangleGeometry(new Rect(x1, y1, x2 - x1, y2 - y1)));
            }
        }

        double startX = first == null ? left : Math.Max(left, first.GetExtendedCharacterBounds(start).Left);
        double endX = last == null || range.EndByte < 0
            ? right
            : Math.Min(right, last.GetExtendedCharacterBounds(end).Left);

        if (first != null && last != null && first.Top == last.Top)
        {
            Add(startX, first.Top, endX, first.Bottom);
        }
        else
        {
            double bodyTop = top, bodyBottom = bottom;
            if (first != null)
            {
                Add(startX, first.Top, right, first.Bottom);
                bodyTop = first.Bottom;
            }

            if (last != null)
            {
                Add(left, last.Top, endX, last.Bottom);
                bodyBottom = last.Top;
            }

            Add(left, bodyTop, right, bodyBottom);
        }

        if (geometry.Children.Count == 0)
        {
            return;
        }

        var color = (_view.Background as SolidColorBrush)?.Color ?? Color.FromRgb(0x1E, 0x1E, 0x1E);
        var wash = Frozen(Color.FromArgb(BackdropAlpha, color.R, color.G, color.B));
        var bounds = geometry.Bounds;
        var image = new Image
        {
            Source = new DrawingImage(new GeometryDrawing(wash, null, geometry)),
            Width = bounds.Width,
            Height = bounds.Height,
            IsHitTestVisible = false,
        };
        Canvas.SetLeft(image, bounds.Left);
        Canvas.SetTop(image, bounds.Top);
        _layer.AddAdornment(
            AdornmentPositioningBehavior.ViewportRelative, null, null, image, null);
    }

    private void OnSettingsChanged() => Redraw();

    private void OnClosed(object sender, EventArgs e)
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;

        // A view closed under its prompt (Ctrl+F4): the next view would
        // inherit it. Focus may or may not have been dropped first.
        if (_focused || ReferenceEquals(s_promptOwner, this))
        {
            s_promptOwner = null;
            CancelPrompt();
        }

        VSNeoSettings.Changed -= OnSettingsChanged;
        if (_subscribedTo != null)
        {
            _subscribedTo.OverlayLabelsChanged -= OnLabelsChanged;
            _subscribedTo.HighlightsChanged -= OnHighlightsChanged;
        }

        if (Interlocked.Exchange(ref _readyHooked, 0) == 1)
        {
            VSNeo_ExtensionPackage.SessionReadyChanged -= OnSessionReady;
        }

        _view.GotAggregateFocus -= OnGotFocus;
        _view.LostAggregateFocus -= OnLostFocus;
        _view.Closed -= OnClosed;
    }
}
