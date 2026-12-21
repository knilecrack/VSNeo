using System;

namespace VSNeo_Extension.Nvim;

/// <summary>
/// Which Neovim versions VSNeo runs against: refused below
/// <see cref="Minimum"/>, warned about outside the tested minors and on any
/// prerelease. Pure, unit-tested.
/// </summary>
internal static class NvimVersionSupport
{
    /// <summary>
    /// The oldest nvim the companion works on. 0.10 loaded it but failed
    /// most of the Lua suites; 0.11 fails one (insert-mapping ownership).
    /// </summary>
    public static readonly Version Minimum = new(0, 11);

    /// <summary>
    /// The minor releases the companion suites gate on, as a range. Keep in
    /// step with NVIM_OLDEST and NVIM_NEWEST in .github/workflows/build.yml.
    /// </summary>
    public static readonly Version OldestTested = new(0, 12);
    public static readonly Version NewestTested = new(0, 13);

    /// <summary>"0.12.7", or "0.13.0-dev" for a prerelease (a nightly build).</summary>
    public static string Describe(Version version, bool prerelease) =>
        version.ToString(3) + (prerelease ? "-dev" : string.Empty);

    /// <summary>Why this nvim cannot run VSNeo at all, or null when it can.</summary>
    public static string? Refusal(Version version, bool prerelease, string nvimPath) =>
        version < Minimum
            ? "Neovim " + Minimum.ToString(2) + " or newer is required; "
              + nvimPath + " reports " + Describe(version, prerelease) + "."
            : null;

    /// <summary>
    /// A warning when this nvim runs but is not what VSNeo is tested with,
    /// or null. Upstream removes things between releases (0.13 dropped the
    /// BufModifiedSet event), so an untested nvim is the first suspect when
    /// the companion fails.
    /// </summary>
    public static string? Warning(Version version, bool prerelease)
    {
        var minor = new Version(version.Major, version.Minor);
        if (minor >= OldestTested && minor <= NewestTested && !prerelease)
        {
            return null;
        }

        string what = prerelease
            ? "a development build; VSNeo is tested with releases"
            : minor > NewestTested ? "newer than VSNeo is tested with" : "older than VSNeo is tested with";
        return "Neovim " + Describe(version, prerelease) + " is " + what
               + " (" + OldestTested.ToString(2) + " to " + NewestTested.ToString(2)
               + "). If VSNeo misbehaves, point Tools > Options > VSNeo > Neovim path at a "
               + NewestTested.ToString(2) + " release.";
    }
}
