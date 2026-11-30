using System;
using System.Runtime.InteropServices;
using System.Windows.Input;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Tells a mouse drag's caret moves from the click that started it. A
/// press's first caret move is the click - a jump worth animating; every
/// later one while the same press is still held is the drag. UI thread;
/// a mutable struct held in a field, so never copy it.
///
/// A click that moves nothing (on the caret itself) claims nothing, so
/// the drag that follows would hand its first caret move to this rule as
/// the click, and animate. The press's pointer position settles it: a
/// first caret move with the pointer already past the system's drag
/// distance from where the button went down is the drag.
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

    // Where the pointer was at the last counted press, in screen pixels.
    // s_pressKnown is false when GetCursorPos failed for it (no input
    // desktop); the press then keeps the plain first-move-is-the-click rule.
    private static POINT s_pressAt;
    private static bool s_pressKnown;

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
        bool drag = _seen == press || MovedSincePress();
        _seen = press;
        return drag && Mouse.Captured != null;
    }

    /// <summary>
    /// Has the pointer left the press point by more than the system's drag
    /// distance? Only asked for a press nobody claimed yet: a click's own
    /// caret move happens with the pointer still where the button went down.
    /// Pixels on both sides (GetCursorPos, SM_CXDRAG/SM_CYDRAG), so no DIP
    /// conversion; the metrics are the primary monitor's, which is close
    /// enough for a threshold of a few pixels. Three calls into user32 at
    /// most, no allocation.
    /// </summary>
    private static bool MovedSincePress()
    {
        if (!s_pressKnown || !GetCursorPos(out POINT now))
        {
            return false;
        }

        return Math.Abs(now.X - s_pressAt.X) > GetSystemMetrics(SM_CXDRAG)
            || Math.Abs(now.Y - s_pressAt.Y) > GetSystemMetrics(SM_CYDRAG);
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
                s_pressKnown = GetCursorPos(out s_pressAt);
            }
        };
    }

    private const int SM_CXDRAG = 68;
    private const int SM_CYDRAG = 69;

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT
    {
        public int X;
        public int Y;
    }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetCursorPos(out POINT point);

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int index);
}
