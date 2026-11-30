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
    private static int s_presses;
    private static bool s_hooked;

    private int _seen;

    /// <summary>
    /// Ask on every caret move, before any early return, so the click is
    /// always the move that claims its press.
    /// </summary>
    public bool IsDrag()
    {
        if (Mouse.LeftButton != MouseButtonState.Pressed)
        {
            return false;
        }

        int press = s_presses;
        bool drag = _seen == press;
        _seen = press;
        return drag;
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
            if (e.StagingItem.Input is MouseButtonEventArgs m
                && m.RoutedEvent == Mouse.PreviewMouseDownEvent
                && m.ChangedButton == MouseButton.Left)
            {
                s_presses++;
            }
        };
    }
}
