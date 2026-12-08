using System.Collections.Generic;
using VSNeo_Extension.Editor;
using Xunit;

namespace VSNeo.Tests;

public class WholeWordMatchesTests
{
    private const string Text = "CreateDucks(); ScenarioCreateDucks(); CreateDucksAsync();\nvoid CreateDucks() {}";

    [Fact]
    public void All_skips_the_word_inside_longer_identifiers()
    {
        // 0: CreateDucks(); 15: ScenarioCreateDucks; 38: CreateDucksAsync; 63: CreateDucks()
        Assert.Equal(new[] { 0, 63 }, WholeWordMatches.All(Text, "CreateDucks"));
    }

    [Theory]
    [InlineData(0)]   // on the first character
    [InlineData(5)]   // inside
    [InlineData(11)]  // just after it, where an insertion point sits
    public void WordAt_finds_the_word_under_or_just_before_the_caret(int offset)
    {
        Assert.True(WholeWordMatches.WordAt(Text, offset, out int start, out int length));
        Assert.Equal("CreateDucks", Text.Substring(start, length));
    }

    [Fact]
    public void WordAt_is_false_between_words()
    {
        Assert.False(WholeWordMatches.WordAt("a  b", 2, out _, out _));
    }

    [Theory]
    [InlineData(11, "ScenarioCreateDucks")] // on '(': the next word on the line, as * takes it
    [InlineData(5, "CreateDucks")]          // on a word: that word
    public void WordAt_star_takes_the_next_word_on_the_line(int offset, string word)
    {
        Assert.True(WholeWordMatches.WordAt(Text, offset, out int start, out int length, star: true));
        Assert.Equal(word, Text.Substring(start, length));
    }

    [Fact]
    public void WordAt_star_stays_on_the_line()
    {
        // after the last word of line 1, line 2's void is not taken
        Assert.False(WholeWordMatches.WordAt(Text, 56, out _, out _, star: true));
    }

    [Theory]
    [InlineData("x = CreateFoo", 13, 4)]  // a word
    [InlineData("  y = Foo", 9, 6)]       // a shorter word: its own start, not the primary's width
    [InlineData("foo(  ", 6, 3)]          // blanks, then punctuation as its own run
    [InlineData("   ", 3, 0)]             // blanks only: to the line's start
    public void WordBackStart_stops_where_ctrl_w_does(string line, int col, int expected)
    {
        Assert.Equal(expected, WholeWordMatches.WordBackStart(line, col));
    }

    [Fact]
    public void WordAt_takes_underscores_and_digits_as_part_of_the_word()
    {
        Assert.True(WholeWordMatches.WordAt("x = _duck2;", 6, out int start, out int length));
        Assert.Equal("_duck2", "x = _duck2;".Substring(start, length));
    }

    [Fact]
    public void Next_goes_forward_then_wraps_and_skips_taken()
    {
        var taken = new HashSet<int> { 0 };
        Assert.Equal(63, WholeWordMatches.Next(Text, "CreateDucks", 0, taken));

        taken.Add(63);
        Assert.Equal(-1, WholeWordMatches.Next(Text, "CreateDucks", 63, taken));

        // from the last one, the first not yet taken is found by wrapping
        Assert.Equal(0, WholeWordMatches.Next(Text, "CreateDucks", 63, new HashSet<int> { 63 }));
    }

    [Fact]
    public void All_matches_case_exactly()
    {
        Assert.Equal(new[] { 5 }, WholeWordMatches.All("duck Duck", "Duck"));
    }
}
