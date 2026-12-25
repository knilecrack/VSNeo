using System.Linq;
using VSNeo.Seeky;
using Xunit;

namespace VSNeo.Tests;

public class SeekyBookmarkExportTests
{
    private static SeekyBookmarkExport.Target Row(string path, int line) => new(path, line, "text");

    [Fact]
    public void Order_is_kept_and_a_line_is_taken_once()
    {
        var taken = SeekyBookmarkExport.Select(
            [Row(@"C:\a.cs", 5), Row(@"C:\b.cs", 1), Row(@"c:\A.cs", 5), Row(@"C:\a.cs", 6)], out int overCap);

        Assert.Equal([@"C:\a.cs:5", @"C:\b.cs:1", @"C:\a.cs:6"], taken.Select(t => t.Path + ":" + t.Line));
        Assert.Equal(0, overCap);
    }

    [Fact]
    public void An_export_stops_at_the_cap_and_counts_what_it_left_out()
    {
        var rows = Enumerable.Range(1, SeekyBookmarkExport.Cap + 6).Select(i => Row(@"C:\a.cs", i))
            .Append(Row(@"C:\a.cs", 1));   // a repeat is not counted as left out

        var taken = SeekyBookmarkExport.Select(rows, out int overCap);

        Assert.Equal(SeekyBookmarkExport.Cap, taken.Count);
        Assert.Equal(SeekyBookmarkExport.Cap, taken[taken.Count - 1].Line);
        Assert.Equal(6, overCap);
    }

    [Fact]
    public void A_row_without_a_path_is_skipped_and_a_line_below_one_is_the_first()
    {
        var taken = SeekyBookmarkExport.Select([Row(string.Empty, 3), Row(@"C:\a.cs", 0)], out _);

        Assert.Single(taken);
        Assert.Equal(1, taken[0].Line);
    }

    [Theory]
    [InlineData(1, 0, 0, 0, "1 bookmark added")]
    [InlineData(3, 0, 0, 0, "3 bookmarks added")]
    [InlineData(0, 2, 0, 0, "0 bookmarks added, 2 already there")]
    [InlineData(25, 1, 2, 4, "25 bookmarks added, 1 already there, 2 failed (see the Seeky log), 4 over the limit of 25 left out")]
    public void The_status_says_what_happened(int added, int alreadyThere, int failed, int overCap, string expected)
    {
        Assert.Equal(expected, SeekyBookmarkExport.Describe(added, alreadyThere, failed, overCap));
    }
}
