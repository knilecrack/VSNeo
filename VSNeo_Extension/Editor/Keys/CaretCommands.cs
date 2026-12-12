using System;
using Microsoft.VisualStudio.Shell;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Visual Studio's add-a-caret commands, recognized in the command filter
/// whichever key, menu or rebinding ran them. Shift+Alt+. with no selection
/// first selects the word under the caret - one selection, not several - and
/// in normal mode nvim's next cursor report reset that selection, so the
/// second press started over and never added a caret. The filter tells the
/// caret synchronizer one is coming (CursorSynchronizer.ExpectCaretCommand).
///
/// Resolved by name at package load, never hard-coded: the commands' GUID
/// and ID are Visual Studio's to change. The lookup is DTE, off the key
/// path; the filter only compares the cached pairs.
/// </summary>
internal static class CaretCommands
{
    private static readonly (string Name, bool All)[] Names =
    {
        ("Edit.InsertNextMatchingCaret", false),
        ("Edit.InsertCaretsAtAllMatching", true),
    };

    // UI thread only: written at package load, read in the filter's Exec.
    private static (Guid Group, uint Id, bool All)[] s_commands = Array.Empty<(Guid, uint, bool)>();

    /// <summary>UI thread, at package load. A command this version lacks is skipped.</summary>
    public static void Resolve(EnvDTE.DTE dte)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        var found = new System.Collections.Generic.List<(Guid, uint, bool)>(Names.Length);
        foreach (var (name, all) in Names)
        {
            try
            {
                var command = dte.Commands.Item(name, -1);
                found.Add((new Guid(command.Guid), (uint)command.ID, all));
            }
            catch (Exception ex)
            {
                Infrastructure.Log.Write("caret command not found: " + name, ex);
            }
        }

        s_commands = found.ToArray();
    }

    /// <summary>
    /// UI thread, the filter's Exec. A cached comparison, no I/O: whether
    /// the command is one of them, and whether it is the all-matches one.
    /// </summary>
    public static bool Is(Guid group, uint id, out bool all)
    {
        foreach (var (g, i, a) in s_commands)
        {
            if (i == id && g == group)
            {
                all = a;
                return true;
            }
        }

        all = false;
        return false;
    }
}
