using System;
using VSNeo_Extension.Nvim;
using Xunit;

namespace VSNeo.Tests;

/// <summary>
/// Which nvim VSNeo refuses, warns about, or runs quietly. A nightly reports
/// the next release's number with prerelease set, and is warned about even
/// on a tested minor.
/// </summary>
public class NvimVersionSupportTests
{
    [Theory]
    [InlineData("0.12.7", false, null)]          // oldest tested
    [InlineData("0.12.0", false, null)]
    [InlineData("0.12.7", true, "development")]  // a dev build of a tested minor
    [InlineData("0.13.0", false, null)]          // newest tested
    [InlineData("0.13.4", false, null)]
    [InlineData("0.14.0", true, "development")]  // nightly
    [InlineData("0.14.0", false, "newer")]
    [InlineData("0.11.5", false, "older")]
    public void Warning(string version, bool prerelease, string? expected)
    {
        string? warning = NvimVersionSupport.Warning(Version.Parse(version), prerelease);

        if (expected == null)
        {
            Assert.Null(warning);
        }
        else
        {
            Assert.Contains(expected, warning);
            Assert.Contains("0.12 to 0.13", warning);
        }
    }

    [Theory]
    [InlineData("0.10.4", true)]
    [InlineData("0.9.5", true)]
    [InlineData("0.11.0", false)]
    [InlineData("0.13.0", false)]
    public void Refusal_below_the_minimum(string version, bool refused)
    {
        string? refusal = NvimVersionSupport.Refusal(Version.Parse(version), false, "nvim.exe");

        Assert.Equal(refused, refusal != null);
    }

    [Fact]
    public void Prerelease_is_spelled_dev() =>
        Assert.Equal("0.13.0-dev", NvimVersionSupport.Describe(new Version(0, 13, 0), true));
}
