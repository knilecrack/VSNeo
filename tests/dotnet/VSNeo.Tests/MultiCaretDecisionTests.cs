using VSNeo_Extension.Editor;
using VSNeo_Extension.Nvim;
using Xunit;

namespace VSNeo.Tests;

/// <summary>When carets waiting for nvim's insert mode are given up.</summary>
public class MultiCaretDecisionTests
{
    private const int Deadline = 1000;

    [Theory]
    [InlineData(900, VimMode.Normal, 0, false)]     // still waiting
    [InlineData(1001, VimMode.Normal, 0, true)]     // nvim never came
    [InlineData(5000, VimMode.Insert, 40, false)]   // it came in time; the UI thread stalled
    [InlineData(5000, VimMode.Insert, 4000, true)]  // a later insert of the user's own
    [InlineData(5000, VimMode.Normal, 40, true)]    // it came and went
    public void Expired(int now, VimMode mode, int modeTick, bool expected) =>
        Assert.Equal(expected, MultiCaretDecision.Expired(now, Deadline, mode, modeTick));

    [Fact]
    public void Tick_wrap_is_not_a_late_insert()
    {
        int deadline = unchecked(int.MaxValue + 500);
        Assert.False(MultiCaretDecision.Expired(unchecked(deadline + 10), deadline, VimMode.Insert, int.MaxValue - 100));
    }
}
