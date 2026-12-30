using System;
using System.Collections.Generic;
using VSNeo_Extension.Nvim;
using Xunit;

namespace VSNeo.Tests;

/// <summary>
/// hlsearch matches, the whole-buffer count, the highlight colors and the yank
/// segments, driven with the same [args] shapes the companion sends.
/// </summary>
public class SearchStateTests
{
    private static object[] MatchArgs(params long[][] triples)
    {
        var items = new object[triples.Length];
        for (int i = 0; i < triples.Length; i++)
        {
            items[i] = new object[] { triples[i][0], triples[i][1], triples[i][2] };
        }

        return new object[] { items };
    }

    [Fact]
    public void Matches_are_parsed_and_replace_the_list()
    {
        int changes = 0;
        var search = new SearchState();
        search.MatchesChanged += () => changes++;

        search.HandleSearchMatches(MatchArgs(new long[] { 1, 2, 5 }, new long[] { 3, 0, 2 }));

        Assert.Equal(2, search.Matches.Count);
        Assert.Equal(1, search.Matches[0].Line);
        Assert.Equal(2, search.Matches[0].StartByte);
        Assert.Equal(5, search.Matches[0].EndByte);
        Assert.Equal(1, changes);
    }

    [Fact]
    public void Identical_resends_do_not_rebuild_the_adornment()
    {
        int changes = 0;
        var search = new SearchState();
        search.MatchesChanged += () => changes++;

        object[] args = MatchArgs(new long[] { 1, 2, 5 });
        search.HandleSearchMatches(args);
        search.HandleSearchMatches(args);

        Assert.Equal(1, changes);

        search.HandleSearchMatches(MatchArgs(new long[] { 1, 2, 6 }));
        Assert.Equal(2, changes);
    }

    [Fact]
    public void A_new_count_redraws_even_when_the_matches_are_the_same()
    {
        int changes = 0;
        var search = new SearchState();
        search.MatchesChanged += () => changes++;

        object[] args = MatchArgs(new long[] { 1, 2, 5 });
        search.HandleSearchCount(new object[] { 2L, 9L, 0L });
        search.HandleSearchMatches(args);
        Assert.Equal(1, changes);

        // Same count, same matches: nothing to redraw.
        search.HandleSearchCount(new object[] { 2L, 9L, 0L });
        search.HandleSearchMatches(args);
        Assert.Equal(1, changes);

        // An edit above the scanned range: more matches before it, same list.
        search.HandleSearchCount(new object[] { 3L, 10L, 0L });
        search.HandleSearchMatches(args);
        Assert.Equal(2, changes);
        Assert.Equal(3, search.MatchesBefore);

        // Consumed: the next identical resend is quiet again.
        search.HandleSearchMatches(args);
        Assert.Equal(2, changes);
    }

    [Fact]
    public void Empty_matches_clear_the_count()
    {
        int changes = 0;
        var search = new SearchState();
        search.MatchesChanged += () => changes++;
        search.HandleSearchMatches(MatchArgs(new long[] { 1, 2, 5 }));
        search.HandleSearchCount(new object[] { 2L, 9L, 1L });

        search.HandleSearchMatches(new object[0]);

        Assert.Empty(search.Matches);
        Assert.Equal(0, search.MatchesBefore);
        Assert.Equal(-1, search.Total);
        Assert.False(search.TotalIncomplete);
        Assert.Equal(2, changes);
    }

    [Fact]
    public void Count_and_colors_are_recorded()
    {
        var search = new SearchState();
        search.HandleSearchCount(new object[] { 2L, 9L, 1L });
        Assert.Equal(2, search.MatchesBefore);
        Assert.Equal(9, search.Total);
        Assert.True(search.TotalIncomplete);

        int changes = 0;
        search.HighlightsChanged += () => changes++;
        search.HandleHighlights(new object[] { 0x112233L, -1L, 0x445566L });

        Assert.Equal(0x112233, search.SearchColor);
        Assert.Equal(-1, search.CurrentMatchColor);
        Assert.Equal(0x445566, search.YankColor);
        Assert.True(search.CountEnabled);
        Assert.Equal(1, changes);

        // The optional fourth value turns the [n/N] chip off; three values
        // from an older companion leave it on.
        search.HandleHighlights(new object[] { 1L, 2L, 3L, 0L });
        Assert.False(search.CountEnabled);
    }

    [Fact]
    public void Yank_fires_segments_and_ignores_empty_payloads()
    {
        IReadOnlyList<SearchMatch>? flash = null;
        var search = new SearchState();
        search.YankFlashed += segments => flash = segments;

        search.HandleYank(new object[]
        {
            new object[] { new object[] { 4L, 1L, 3L }, new object[] { 5L, 0L, 2L } },
        });

        Assert.NotNull(flash);
        Assert.Equal(2, flash!.Count);
        Assert.Equal(4, flash[0].Line);

        search.HandleYank(new object[0]);
        Assert.Equal(2, flash.Count);
    }

    // ------------------------------------------------------ current match lookup

    [Fact]
    public void Current_match_is_the_first_match_on_the_cursor_line_holding_the_column()
    {
        var matches = new[]
        {
            new SearchMatch(2, 1, 3),
            new SearchMatch(2, 6, 8),
            new SearchMatch(5, 2, 4),
            new SearchMatch(8, 0, 2),
        };

        // First match on line 2: start inclusive, interior, end exclusive.
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 2, 1, inclusiveEnd: false));
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 2, 2, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 2, 3, inclusiveEnd: false));

        // Column before the first match, in the gap, and after the last match.
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 2, 0, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 2, 5, inclusiveEnd: false));
        Assert.Equal(1, SearchState.FindCurrentMatchIndex(matches, 2, 6, inclusiveEnd: false));
        Assert.Equal(1, SearchState.FindCurrentMatchIndex(matches, 2, 7, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 2, 8, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 2, 9, inclusiveEnd: false));

        // Later lines, while earlier matches exist before them.
        Assert.Equal(2, SearchState.FindCurrentMatchIndex(matches, 5, 2, inclusiveEnd: false));
        Assert.Equal(3, SearchState.FindCurrentMatchIndex(matches, 8, 0, inclusiveEnd: false));

        // Lines with no match are never current, including lines between and
        // outside the match lines and one past the last match line.
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 0, 2, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 1, 2, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 3, 2, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 4, 2, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 6, 2, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 7, 2, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 9, 2, inclusiveEnd: false));
    }

    [Fact]
    public void Current_match_of_an_empty_list_is_none()
    {
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(Array.Empty<SearchMatch>(), 0, 0, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(Array.Empty<SearchMatch>(), 0, 0, inclusiveEnd: true));
    }

    [Fact]
    public void Match_end_is_inclusive_only_while_the_search_cmdline_is_open()
    {
        var matches = new[] { new SearchMatch(4, 10, 13) };

        // Start and interior hold in both modes.
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 4, 10, inclusiveEnd: false));
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 4, 12, inclusiveEnd: false));
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 4, 10, inclusiveEnd: true));
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 4, 12, inclusiveEnd: true));

        // EndByte: incsearch's one-past-the-last-character position while a / or ? is open.
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 4, 13, inclusiveEnd: false));
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 4, 13, inclusiveEnd: true));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 4, 14, inclusiveEnd: true));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 4, 9, inclusiveEnd: true));
    }

    [Fact]
    public void Zero_width_match_holds_only_its_own_column_and_only_with_the_inclusive_end()
    {
        var matches = new[]
        {
            new SearchMatch(3, 4, 4),
            new SearchMatch(3, 8, 10),
        };

        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 3, 4, inclusiveEnd: false));
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 3, 4, inclusiveEnd: true));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 3, 3, inclusiveEnd: true));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 3, 5, inclusiveEnd: true));

        // A normal match on the same line keeps the usual rules.
        Assert.Equal(1, SearchState.FindCurrentMatchIndex(matches, 3, 8, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 3, 10, inclusiveEnd: false));
        Assert.Equal(1, SearchState.FindCurrentMatchIndex(matches, 3, 10, inclusiveEnd: true));
    }

    [Fact]
    public void First_match_on_the_line_covering_the_column_wins()
    {
        var matches = new[]
        {
            new SearchMatch(1, 0, 10),  // overlaps the next match
            new SearchMatch(1, 3, 4),
            new SearchMatch(1, 12, 15),
        };

        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 1, 0, inclusiveEnd: false));
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 1, 3, inclusiveEnd: false));
        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 1, 9, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 1, 10, inclusiveEnd: false));
        Assert.Equal(2, SearchState.FindCurrentMatchIndex(matches, 1, 12, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 1, 15, inclusiveEnd: false));
        Assert.Equal(2, SearchState.FindCurrentMatchIndex(matches, 1, 15, inclusiveEnd: true));
    }

    [Fact]
    public void Current_match_is_found_in_a_large_sorted_list()
    {
        // 5,000 matches, one every other line: the shape at the companion's
        // match cap, and a cursor at the end must not walk the whole list.
        var matches = new SearchMatch[5000];
        for (int i = 0; i < matches.Length; i++)
        {
            matches[i] = new SearchMatch(i * 2, 10, 12 + (i % 3));
        }

        Assert.Equal(0, SearchState.FindCurrentMatchIndex(matches, 0, 10, inclusiveEnd: false));
        Assert.Equal(2500, SearchState.FindCurrentMatchIndex(matches, 5000, 10, inclusiveEnd: false));
        Assert.Equal(4999, SearchState.FindCurrentMatchIndex(matches, 9998, 10, inclusiveEnd: false));

        // 9998's match is (10, 13): exclusive end misses, inclusive end holds.
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 9998, 13, inclusiveEnd: false));
        Assert.Equal(4999, SearchState.FindCurrentMatchIndex(matches, 9998, 13, inclusiveEnd: true));

        // A non-match line between matches, past the last line, and before
        // the last match's start column.
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 9999, 10, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 10000, 10, inclusiveEnd: false));
        Assert.Equal(-1, SearchState.FindCurrentMatchIndex(matches, 9998, 9, inclusiveEnd: true));
    }
}
