using System;
using System.Collections.Generic;

namespace VSNeo_Extension.Nvim;

// Jump-label overlays: whether one is up, and its labels.
internal sealed partial class NvimStateHub
{
    /// <summary>
    /// An overlay interaction (jump labels, anything Lua drives) is
    /// collecting keys in nvim. While set, the command filter routes the
    /// keys Visual Studio turns into commands - Escape, Enter, Backspace,
    /// arrows - to nvim, exactly as in CmdLine mode. Read on the key path;
    /// there is deliberately no event.
    /// </summary>
    public bool OverlayActive { get; private set; }

    /// <summary>
    /// The labels the active overlay wants drawn, in nvim coordinates.
    /// Empty when none are active.
    /// </summary>
    public IReadOnlyList<OverlayLabel> OverlayLabels { get; private set; }
        = Array.Empty<OverlayLabel>();

    /// <summary>
    /// The text the active overlay wants dimmed behind its labels (flash.nvim's
    /// backdrop), in nvim coordinates; null when none. Raises
    /// <see cref="OverlayLabelsChanged"/> like the labels it is drawn with.
    /// </summary>
    public OverlayBackdrop? OverlayBackdrop { get; private set; }

    public event Action OverlayLabelsChanged = null!;

    // Set on the UI thread, read on the RPC read thread.
    private volatile bool _overlayPaintDropped;

    /// <summary>
    /// Drops what the overlay has painted, ahead of nvim closing it: the view
    /// it belongs to lost focus and has sent the Escape that ends it. The
    /// overlay itself stays active until nvim says so, so its keys keep
    /// their routing until the prompt is really gone. Labels nvim sent
    /// before it read the Escape are still on the wire: they are refused
    /// until the next vsneo_overlay_active.
    /// </summary>
    public void DropOverlayPaint()
    {
        _overlayPaintDropped = true;
        if (OverlayLabels.Count != 0 || OverlayBackdrop != null)
        {
            OverlayBackdrop = null;
            OverlayLabels = Array.Empty<OverlayLabel>();
            OverlayLabelsChanged?.Invoke();
        }
    }

    /// <summary>
    /// vsneo_overlay_backdrop carries [startLine, startByte, endLine, endByte];
    /// an endByte of -1 runs to the end of that line. Anything else clears it.
    /// </summary>
    private void HandleOverlayBackdrop(object[] args)
    {
        if (_overlayPaintDropped)
        {
            return;
        }

        var m = args != null && args.Length > 0 ? args[0] as object[] : null;
        OverlayBackdrop = m != null && m.Length >= 4
            ? new OverlayBackdrop(ToInt(m[0]), ToInt(m[1]), ToInt(m[2]), ToInt(m[3]))
            : null;
        OverlayLabelsChanged?.Invoke();
    }

    /// <summary>
    /// vsneo_overlay_active opens or closes an overlay interaction. Closing
    /// drops any labels with it, so a driver that crashes mid-interaction
    /// cannot leave paint behind.
    /// </summary>
    private void HandleOverlayActive(object[] args)
    {
        OverlayActive = args != null && args.Length > 0 && ToInt(args[0]) != 0;
        _overlayPaintDropped = false;
        // Opening or closing, nothing of the last overlay survives: one that
        // died mid-prompt must not lend its paint to the next.
        if (OverlayLabels.Count != 0 || OverlayBackdrop != null)
        {
            OverlayBackdrop = null;
            OverlayLabels = Array.Empty<OverlayLabel>();
            OverlayLabelsChanged?.Invoke();
        }
    }

    /// <summary>
    /// vsneo_overlay_labels carries one array of [line, startByte, endByte,
    /// text] entries, the same coordinate convention as search matches.
    /// </summary>
    private void HandleOverlayLabels(object[] args)
    {
        if (_overlayPaintDropped)
        {
            return;
        }

        var items = args != null && args.Length > 0 ? args[0] as object[] : null;
        if (items == null)
        {
            if (OverlayLabels.Count != 0)
            {
                OverlayLabels = Array.Empty<OverlayLabel>();
                OverlayLabelsChanged?.Invoke();
            }

            return;
        }

        var labels = new List<OverlayLabel>(items.Length);
        foreach (var item in items)
        {
            if (item is object[] m && m.Length >= 4)
            {
                labels.Add(new OverlayLabel(
                    ToInt(m[0]), ToInt(m[1]), ToInt(m[2]), AsString(m[3]) ?? string.Empty));
            }
        }

        OverlayLabels = labels;
        OverlayLabelsChanged?.Invoke();
    }
}
