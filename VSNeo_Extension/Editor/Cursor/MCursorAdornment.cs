using System;
using System.ComponentModel.Composition;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;
using Microsoft.VisualStudio.Shell;
using Microsoft.VisualStudio.Text;
using Microsoft.VisualStudio.Text.Editor;
using Microsoft.VisualStudio.Text.Formatting;
using Microsoft.VisualStudio.Utilities;
using VSNeo_Extension.Infrastructure;
using VSNeo_Extension.Nvim;

namespace VSNeo_Extension.Editor;

internal sealed class MCursorLayer
{
    [Export(typeof(AdornmentLayerDefinition))]
    [Name(MCursorAdornment.LayerName)]
    [Order(After = PredefinedAdornmentLayers.Text)]
    [TextViewRole(PredefinedTextViewRoles.Document)]
    // MEF populates this through the Export above; nothing in code assigns it.
    internal AdornmentLayerDefinition _layerDefinition = null!;
}

/// <summary>
/// nvim's own multiple cursors (:h multicursor), drawn in the focused view
/// as translucent blocks: nvim draws them as hl-MCursor into a grid Visual
/// Studio never shows. Driven by vsneo_mcursors [path, flat {row, byte col}];
/// in insert the multi-caret session's real carets take their place, and the
/// companion sends an empty set for the length of it.
/// </summary>
internal sealed class MCursorAdornment
{
    internal const string LayerName = "VSNeoMCursors";

    private static MCursorAdornment? s_drawn;   // UI thread; the one view showing cursors

    private readonly IWpfTextView _view;
    private readonly IAdornmentLayer _layer;
    private ITrackingPoint[] _points = Array.Empty<ITrackingPoint>();

    private MCursorAdornment(IWpfTextView view)
    {
        _view = view;
        _layer = view.GetAdornmentLayer(LayerName);
        view.LayoutChanged += (_, _) => Redraw();
    }

    /// <summary>UI thread. The cursors of the document at <paramref name="path"/>.</summary>
    internal static void Update(string path, int[] flat)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        var view = CursorSynchronizer.Instance?.ActiveView;
        string? viewPath = null;
        if (view != null && !view.IsClosed
            && view.TextBuffer.Properties.TryGetProperty(typeof(ITextDocument), out ITextDocument document))
        {
            viewPath = NvimStateHub.NormalizePath(document.FilePath);
        }

        var target = viewPath != null
            && string.Equals(viewPath, NvimStateHub.NormalizePath(path), StringComparison.OrdinalIgnoreCase)
            ? view!.Properties.GetOrCreateSingletonProperty(() => new MCursorAdornment(view))
            : null;

        if (s_drawn != null && s_drawn != target)
        {
            s_drawn.Set(Array.Empty<int>());
        }

        s_drawn = target;
        target?.Set(flat);
    }

    /// <summary>
    /// UI thread, when a view gets focus. Another view of the document takes
    /// the cursors along: they are the buffer's, so nothing changed for nvim
    /// and no push comes. Another document's arrive with its own push.
    /// </summary>
    internal static void Follow(IWpfTextView view)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        var from = s_drawn;
        if (from == null || from._points.Length == 0 || ReferenceEquals(from._view, view)
            || !ReferenceEquals(from._view.TextBuffer, view.TextBuffer))
        {
            return;
        }

        var target = view.Properties.GetOrCreateSingletonProperty(() => new MCursorAdornment(view));
        target._points = from._points;   // tracking points: good for any view of the buffer
        from.Set(Array.Empty<int>());
        s_drawn = target;
        target.Redraw();
    }

    /// <summary>UI thread. Whether nvim has extra cursors drawn in this view.</summary>
    internal static bool HasCursors(IWpfTextView view) =>
        view.Properties.TryGetProperty(typeof(MCursorAdornment), out MCursorAdornment adornment)
        && adornment._points.Length > 0;

    private void Set(int[] flat)
    {
        var snapshot = _view.TextSnapshot;
        var points = new ITrackingPoint[flat.Length / 2];
        int n = 0;
        for (int i = 0; i + 1 < flat.Length; i += 2)
        {
            if (flat[i] < 0 || flat[i] >= snapshot.LineCount)
            {
                continue;   // the mirror has not caught up; the next push redraws
            }

            var line = snapshot.GetLineFromLineNumber(flat[i]);
            int col = Math.Min(ColumnMapper.ByteToChar(line, flat[i + 1]), line.Length);
            points[n++] = snapshot.CreateTrackingPoint(line.Start.Position + col, PointTrackingMode.Positive);
        }

        Array.Resize(ref points, n);
        _points = points;
        Redraw();
    }

    private void Redraw()
    {
        using var perf = Perf.Time("MCursorAdornment.Redraw");
        _layer.RemoveAllAdornments();
        if (_points.Length == 0 || _view.IsClosed || _view.InLayout)
        {
            return;
        }

        var brush = _view.FormattedLineSource?.DefaultTextProperties.ForegroundBrush ?? Brushes.Gray;
        double columnWidth = _view.FormattedLineSource?.ColumnWidth ?? 8;
        var snapshot = _view.TextSnapshot;
        foreach (var tracking in _points)
        {
            try
            {
                var point = tracking.GetPoint(snapshot);
                var viewLine = _view.TextViewLines.GetTextViewLineContainingBufferPosition(point);
                if (viewLine == null || viewLine.VisibilityState == VisibilityState.Hidden
                    || viewLine.VisibilityState == VisibilityState.Unattached)
                {
                    continue;   // off screen, or inside a collapsed region
                }

                // Past the line's last character (an empty line, A): one column.
                var bounds = point.Position < point.GetContainingLine().End.Position
                    ? viewLine.GetCharacterBounds(point)
                    : new TextBounds(viewLine.GetCharacterBounds(viewLine.End).Left, viewLine.TextTop,
                        columnWidth, viewLine.TextHeight, viewLine.TextTop, viewLine.TextHeight);

                var block = new Rectangle
                {
                    Width = Math.Max(1, bounds.Width),
                    Height = viewLine.TextHeight,
                    Fill = brush,
                    Opacity = 0.4,
                    IsHitTestVisible = false,
                };
                Canvas.SetLeft(block, bounds.Left);
                Canvas.SetTop(block, viewLine.TextTop);
                _layer.AddAdornment(AdornmentPositioningBehavior.ViewportRelative, null, null, block, null);
            }
            catch (Exception)
            {
                // Mid-layout or a stale point: a missing block is recoverable.
            }
        }
    }
}
