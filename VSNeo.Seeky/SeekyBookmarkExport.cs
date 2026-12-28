using System;
using System.Collections.Generic;

namespace VSNeo.Seeky;

/// <summary>
/// Which picker rows one bookmark export takes. Pure, unit-tested; the Visual
/// Studio side is <see cref="SeekyBookmarks"/>.
/// </summary>
internal static class SeekyBookmarkExport
{
    /// <summary>
    /// The most bookmarks one export adds. Bookmarks are kept and walked one
    /// by one, so a list is curated, not dumped (that is quickfix), and each
    /// one loads its file on the UI thread.
    /// </summary>
    internal const int Cap = 25;

    internal readonly struct Target(string path, int line, string text)
    {
        public string Path { get; } = path;

        /// <summary>1-based, as the page sends it.</summary>
        public int Line { get; } = line;

        public string Text { get; } = text;
    }

    /// <summary>
    /// The rows to bookmark: order kept, one per file and line, at most
    /// <see cref="Cap"/>. <paramref name="overCap"/> is how many distinct
    /// rows were left out.
    /// </summary>
    internal static List<Target> Select(IEnumerable<Target> rows, out int overCap)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var taken = new List<Target>();
        overCap = 0;
        foreach (Target row in rows)
        {
            if (string.IsNullOrEmpty(row.Path) || !seen.Add(row.Path + "|" + Math.Max(1, row.Line)))
            {
                continue;
            }

            if (taken.Count < Cap)
            {
                taken.Add(new Target(row.Path, Math.Max(1, row.Line), row.Text));
            }
            else
            {
                overCap++;
            }
        }

        return taken;
    }

    /// <summary>What the picker's status line says after an export.</summary>
    internal static string Describe(int added, int alreadyThere, int failed, int overCap)
    {
        string text = added == 1 ? "1 bookmark added" : added + " bookmarks added";
        if (alreadyThere > 0)
        {
            text += ", " + alreadyThere + " already there";
        }

        if (failed > 0)
        {
            text += ", " + failed + " failed (see the Seeky log)";
        }

        if (overCap > 0)
        {
            text += ", " + overCap + " over the limit of " + Cap + " left out";
        }

        return text;
    }
}
