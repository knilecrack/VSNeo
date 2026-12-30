using System;
using System.Collections.Generic;

namespace VSNeo_Extension.Nvim;

/// <summary>
/// hlsearch state: the match list the adornment and scrollbar draw, the
/// whole-buffer count for the [n/N] chip, the highlight colors, and the yank
/// flash segments.
///
/// Split out of NvimStateHub so the list comparison and the count bookkeeping
/// can be tested without the RPC hub. Everything runs on the RPC read thread;
/// readers see a whole list reference swapped at once.
/// </summary>
internal sealed class SearchState
{
    /// <summary>
    /// The current hlsearch matches for nvim's current buffer, in nvim
    /// coordinates. Empty when hlsearch is off or there are no matches.
    /// </summary>
    public IReadOnlyList<SearchMatch> Matches { get; private set; } = Array.Empty<SearchMatch>();

    /// <summary>
    /// Whole-buffer figures for the [n/N] chip, from searchcount() in the
    /// companion: how many matches precede the scanned range (so the index
    /// within <see cref="Matches"/> becomes an index in the buffer), the
    /// total, and whether the total is a floor (the walk timed out).
    /// </summary>
    public int MatchesBefore { get; private set; }
    public int Total { get; private set; } = -1;
    public bool TotalIncomplete { get; private set; }

    /// <summary>Whether the [current/total] chip is drawn. On by default.</summary>
    public bool CountEnabled { get; private set; } = true;

    /// <summary>
    /// Colors the adornments draw with, straight from nvim's highlight
    /// groups: Search, CurSearch (or IncSearch), IncSearch. -1 when the group
    /// has no background; the adornments fall back to their defaults.
    /// </summary>
    public int SearchColor { get; private set; } = -1;
    public int CurrentMatchColor { get; private set; } = -1;
    public int YankColor { get; private set; } = -1;

    /// <summary>
    /// Index in <paramref name="matches"/> of the match the caret is on, or
    /// -1 when there is none. <paramref name="matches"/> is the companion's
    /// list, sorted by line. The looked-up match is the first one on
    /// <paramref name="line"/> that holds <paramref name="byteColumn"/>; the
    /// search binary-searches the first match whose line is at least
    /// <paramref name="line"/> and then inspects only that line's matches, so
    /// a cursor far down a big list does not walk past every match above it.
    ///
    /// A match holds the column when <c>StartByte &lt;= byteColumn</c> and
    /// either <c>byteColumn &lt; EndByte</c>, or, while a <c>/</c> or <c>?</c>
    /// command line is open (<paramref name="inclusiveEnd"/>), <c>byteColumn
    /// == EndByte</c> as well: incsearch parks the cursor one past the last
    /// character. A zero-width match (<c>StartByte == EndByte</c>) therefore
    /// holds the column only at its own position and only with
    /// <paramref name="inclusiveEnd"/>. When several matches on the line cover
    /// the column, the first in the list wins.
    /// </summary>
    public static int FindCurrentMatchIndex(
        IReadOnlyList<SearchMatch> matches, int line, int byteColumn, bool inclusiveEnd)
    {
        if (matches == null || matches.Count == 0)
        {
            return -1;
        }

        // First index whose Line is at least `line`.
        int lo = 0, hi = matches.Count;
        while (lo < hi)
        {
            int mid = lo + ((hi - lo) >> 1);
            if (matches[mid].Line < line)
            {
                lo = mid + 1;
            }
            else
            {
                hi = mid;
            }
        }

        for (int i = lo; i < matches.Count && matches[i].Line == line; i++)
        {
            SearchMatch match = matches[i];
            if (match.StartByte <= byteColumn
                && (byteColumn < match.EndByte || (inclusiveEnd && byteColumn == match.EndByte)))
            {
                return i;
            }
        }

        return -1;
    }

    public event Action? MatchesChanged;
    public event Action? HighlightsChanged;

    /// <summary>
    /// Something was yanked: [line, startByte, endByte] triples in nvim
    /// coordinates. Fire-and-forget; the adornment owns how long the flash
    /// stays up.
    /// </summary>
    public event Action<IReadOnlyList<SearchMatch>>? YankFlashed;

    public void HandleSearchCount(object[] args)
    {
        if (args == null || args.Length < 3)
        {
            return;
        }

        int before = Math.Max(0, NvimStateHub.ToInt(args[0]));
        int total = Math.Max(0, NvimStateHub.ToInt(args[1]));
        bool incomplete = NvimStateHub.ToInt(args[2]) != 0;
        if (before != MatchesBefore || total != Total || incomplete != TotalIncomplete)
        {
            _countChanged = true;
        }

        MatchesBefore = before;
        Total = total;
        TotalIncomplete = incomplete;
    }

    // Set when a count arrives that differs from the one drawn. The count
    // always comes right before its matches, and an unchanged match list
    // fires nothing - but the chip still has to redraw: an edit above the
    // scanned range moves MatchesBefore without moving a match on screen, and
    // a count the companion skipped while typing arrives later with the same
    // matches.
    private bool _countChanged;

    /// <summary>
    /// vsneo_search_matches carries the matches computed by the Lua companion:
    /// one array of [line, startByte, endByte] triples.
    /// </summary>
    public void HandleSearchMatches(object[] args)
    {
        if (args == null || args.Length == 0 || !(args[0] is object[] items))
        {
            MatchesBefore = 0;
            Total = -1;
            TotalIncomplete = false;
            _countChanged = false;
            if (Matches.Count != 0)
            {
                Matches = Array.Empty<SearchMatch>();
                MatchesChanged?.Invoke();
            }

            return;
        }

        var matches = new List<SearchMatch>(items.Length);
        foreach (var item in items)
        {
            if (item is object[] m && m.Length >= 3)
            {
                matches.Add(new SearchMatch(
                    NvimStateHub.ToInt(m[0]), NvimStateHub.ToInt(m[1]), NvimStateHub.ToInt(m[2])));
            }
        }

        // The Lua side resends the full list after every edit even when the
        // matches did not move (typing elsewhere in the buffer); re-firing
        // would rebuild the adornment for nothing.
        IReadOnlyList<SearchMatch> current = Matches;
        if (current.Count == matches.Count)
        {
            bool same = true;
            for (int i = 0; i < matches.Count; i++)
            {
                SearchMatch a = current[i];
                SearchMatch b = matches[i];
                if (a.Line != b.Line || a.StartByte != b.StartByte || a.EndByte != b.EndByte)
                {
                    same = false;
                    break;
                }
            }

            if (same && !_countChanged)
            {
                return;
            }
        }

        _countChanged = false;
        Matches = matches;
        MatchesChanged?.Invoke();
    }

    /// <summary>
    /// vsneo_highlights carries three positional colors from the companion:
    /// Search, CurSearch (or IncSearch), IncSearch - 0xRRGGBB, or -1 when the
    /// group has no background and the adornment keeps its default.
    /// </summary>
    public void HandleHighlights(object[] args)
    {
        if (args == null || args.Length < 3)
        {
            return;
        }

        SearchColor = NvimStateHub.ToInt(args[0]);
        CurrentMatchColor = NvimStateHub.ToInt(args[1]);
        YankColor = NvimStateHub.ToInt(args[2]);
        // Optional tail: an older companion sends three values, and the
        // counter stays on.
        CountEnabled = args.Length < 4 || NvimStateHub.ToInt(args[3]) != 0;
        HighlightsChanged?.Invoke();
    }

    /// <summary>
    /// vsneo_yank carries the yanked region as [line, startByte, endByte]
    /// triples, the same shape as search matches. Purely an event: nothing
    /// here caches it, the flash is transient by definition.
    /// </summary>
    public void HandleYank(object[] args)
    {
        if (args == null || args.Length == 0 || !(args[0] is object[] items))
        {
            return;
        }

        var segments = new List<SearchMatch>(items.Length);
        foreach (var item in items)
        {
            if (item is object[] m && m.Length >= 3)
            {
                segments.Add(new SearchMatch(
                    NvimStateHub.ToInt(m[0]), NvimStateHub.ToInt(m[1]), NvimStateHub.ToInt(m[2])));
            }
        }

        if (segments.Count > 0)
        {
            YankFlashed?.Invoke(segments);
        }
    }
}
