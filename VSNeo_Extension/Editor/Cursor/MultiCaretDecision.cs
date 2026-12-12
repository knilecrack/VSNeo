using VSNeo_Extension.Nvim;

namespace VSNeo_Extension.Editor;

/// <summary>
/// When carets waiting for nvim's insert mode are given up. Pure,
/// unit-tested; the caller owns the fields and the clock.
/// </summary>
internal static class MultiCaretDecision
{
    /// <summary>
    /// Past the deadline - unless nvim did reach insert in time and only the
    /// UI thread was late to look: after a stall the carets and the text
    /// typed for them used to be dropped with the insert right there.
    /// </summary>
    public static bool Expired(int now, int deadline, VimMode mode, int modeTick) =>
        unchecked(now - deadline) > 0
        && !(mode == VimMode.Insert && unchecked(modeTick - deadline) <= 0);
}
