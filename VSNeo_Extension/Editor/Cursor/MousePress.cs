using System.Windows.Input;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Tells a mouse drag's caret moves from the click that started it. A
/// press's first caret move is the click - a jump worth animating; every
/// later one while the same press is still held is the drag. UI thread;
/// a mutable struct held in a field, so never copy it.
///
/// Presses are counted app-wide, not on the text view: a click on a
/// margin (line numbers, outlining) moves the caret too, and a view-only
/// mouse-down hook never saw it, so the margin click inherited the last
/// in-view press and was taken for a drag.
/// </summary>
internal struct MousePress
{
    // From 1: a fresh instance's _seen (0) must never match a press it has
    // not seen, or the first move of a view's first press read as a drag.
    private static int s_presses = 1;
    private static bool s_hooked;

    private int _seen;

    /// <summary>
    /// Ask on every caret move, before any early return, so the click is
    /// always the move that claims its press.
    /// </summary>
    public bool IsDrag()
    {
        // A drag holds WPF mouse capture (the text view, or a margin selecting
        // lines). A press in a native window is never counted by the hook
        // below, and a jump it makes with the button still down (a
        // double-click that navigates on its second press) is not a drag.
        // The press is claimed first, captured or not: Visual Studio may move
        // the caret for the click before it takes capture.
        if (Mouse.LeftButton != MouseButtonState.Pressed)
        {
            return false;
        }

        int press = s_presses;
        bool drag = _seen == press;
        _seen = press;
        return drag && Mouse.Captured != null;
    }

    /// <summary>
    /// UI thread, from the owner's constructor: hooked before the first
    /// press it has to count, or that press would read as a drag.
    /// </summary>
    public static void Hook()
    {
        if (s_hooked)
        {
            return;
        }

        s_hooked = true;
        InputManager.Current.PreNotifyInput += (s, e) =>
        {
            using var perf = Infrastructure.Perf.Time("MousePress.PreNotifyInput");
            if (e.StagingItem.Input is MouseButtonEventArgs m
                && m.RoutedEvent == Mouse.PreviewMouseDownEvent
                && m.ChangedButton == MouseButton.Left)
            {
                s_presses++;
            }
        };
    }
}
