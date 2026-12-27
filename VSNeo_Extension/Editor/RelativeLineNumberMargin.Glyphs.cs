using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Media;

namespace VSNeo_Extension.Editor;

// Shaped numbers, cached: the glyph cache and its key.
internal sealed partial class RelativeLineNumberMargin
{
    // One shaped glyph run per displayed number and font configuration,
    // shared by every margin: the per-repaint cost is a dictionary lookup
    // and a DrawGlyphRun per visible line. It used to be per margin, so every
    // document opened (and every zoom step back and forth) re-shaped the
    // whole screenful from scratch. UI thread only, like every margin.
    //
    // A GlyphRun, not a FormattedText: DrawText re-runs WPF's text formatter
    // on every call, cached FormattedText or not, and with relative numbers
    // every caret-line change redraws every visible line. DrawGlyphRun blits
    // already-shaped glyphs. The brush is applied at draw time, so the caret
    // line's color needs no cache entry of its own.
    private static readonly Dictionary<GlyphKey, NumberGlyph> Glyphs =
        new Dictionary<GlyphKey, NumberGlyph>();

    private sealed class NumberGlyph
    {
        public GlyphRun? Run;          // null: use the FormattedText fallback
        public FormattedText? Text;
        public double Width;
        public double Height;
    }

    // Font size x zoom x DPI combinations multiply; a user zooming through
    // every step should not grow this without bound.
    private const int GlyphCacheLimit = 4096;

    private readonly struct GlyphKey : IEquatable<GlyphKey>
    {
        public readonly int Number;
        public readonly double Size;
        public readonly double PixelsPerDip;
        public readonly Typeface Typeface;
        public readonly bool Bold;

        public GlyphKey(int number, double size, double pixelsPerDip, Typeface typeface, bool bold)
        {
            Number = number;
            Size = size;
            PixelsPerDip = pixelsPerDip;
            Typeface = typeface;
            Bold = bold;
        }

        public bool Equals(GlyphKey o) =>
            Number == o.Number && Size == o.Size && PixelsPerDip == o.PixelsPerDip
            && Bold == o.Bold && Typeface.Equals(o.Typeface);

        public override bool Equals(object? obj) => obj is GlyphKey k && Equals(k);

        public override int GetHashCode()
        {
            unchecked
            {
                int h = Number;
                h = h * 397 ^ Size.GetHashCode();
                h = h * 397 ^ PixelsPerDip.GetHashCode();
                h = h * 397 ^ Typeface.GetHashCode();
                return h * 397 ^ (Bold ? 1 : 0);
            }
        }
    }

    // Per render, for the slow-render detail line.
    private int _shapedThisRender;
    private double _pixelsPerDip = 1;

    // The cursor line's number (Vim's CursorLineNr): the mode color while
    // the mode-line tint is on, a brighter foreground otherwise. The glyphs
    // come from the shared cache (bold); only the brush is per color.
    private SolidColorBrush? _caretBrush;
    private Color _caretBrushColor;

    private Brush CaretBrush()
    {
        var state = VSNeo_ExtensionPackage.Session?.State;
        Color color = _caretForeground;
        if (state != null && state.ModeLineEnabled
            && ModeLineTint.TintColor(state, state.Mode) is Color tint)
        {
            color = tint;
        }

        if (_caretBrush == null || _caretBrushColor != color)
        {
            _caretBrush = new SolidColorBrush(color);
            _caretBrush.Freeze();
            _caretBrushColor = color;
        }

        return _caretBrush;
    }

    private NumberGlyph GlyphFor(int number, double fontSize, bool bold)
    {
        var key = new GlyphKey(number, fontSize, _pixelsPerDip, _typeface, bold);
        if (Glyphs.TryGetValue(key, out var cached))
        {
            return cached;
        }

        if (Glyphs.Count >= GlyphCacheLimit)
        {
            Glyphs.Clear();
        }
        var glyph = Shape(number, fontSize, bold);
        Glyphs[key] = glyph;
        _shapedThisRender++;
        return glyph;
    }

    private NumberGlyph Shape(int number, double fontSize, bool bold)
    {
        var text = number.ToString(CultureInfo.InvariantCulture);
        var typeface = bold
            ? new Typeface(_typeface.FontFamily, _typeface.Style, FontWeights.Bold, _typeface.Stretch)
            : _typeface;

        // Digits only, so no shaping beyond a character-to-glyph lookup. A
        // font without one of the glyphs (or without a real GlyphTypeface)
        // stays on the FormattedText path so fallback fonts still work.
        // The run's origin is the baseline at (0, 0); OnRender translates it.
        if (typeface.TryGetGlyphTypeface(out var glyphTypeface))
        {
            var indices = new ushort[text.Length];
            var advances = new double[text.Length];
            double width = 0;
            bool supported = true;
            for (int i = 0; i < text.Length; i++)
            {
                if (!glyphTypeface.CharacterToGlyphMap.TryGetValue(text[i], out var glyph)
                    || !glyphTypeface.AdvanceWidths.TryGetValue(glyph, out var advance))
                {
                    supported = false;
                    break;
                }

                indices[i] = glyph;
                advances[i] = advance * fontSize;
                width += advances[i];
            }

            if (supported)
            {
                try
                {
                    var family = typeface.FontFamily;
                    var run = new GlyphRun(glyphTypeface, 0, false, fontSize, (float)_pixelsPerDip, indices,
                        new Point(0, family.Baseline * fontSize), advances, null, text.ToCharArray(),
                        null, null, null, null);
                    return new NumberGlyph
                    {
                        Run = run,
                        Width = width,
                        Height = family.LineSpacing * fontSize,
                    };
                }
                catch
                {
                    // An unusual font can expose glyph metrics yet reject the
                    // run; the FormattedText fallback below still renders it.
                }
            }
        }

        var formatted = new FormattedText(
            text,
            CultureInfo.InvariantCulture,
            FlowDirection.LeftToRight,
            typeface,
            fontSize,
            _foreground,
            _pixelsPerDip);
        return new NumberGlyph
        {
            Text = formatted,
            Width = formatted.Width,
            Height = formatted.Height,
        };
    }
}
