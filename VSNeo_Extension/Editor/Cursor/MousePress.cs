using System.Windows.Input;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Tells a mouse drag's caret moves from the click that started it. A
/// press's first caret move is the click - a jump worth animating; every
/// later one while the left button is still held is the drag. UI thread;
/// a mutable struct held in a field, so never copy it.
/// </summary>
internal struct MousePress
{
    private bool _moved;

    /// <summary>The view's PreviewMouseLeftButtonDown.</summary>
    public void Begin() => _moved = false;

    /// <summary>
    /// Call once per caret move: whether this move is part of a drag.
    /// Reads the button live, so a release outside the view (whose up
    /// event the view never sees) ends the drag all the same.
    /// </summary>
    public bool IsDrag()
    {
        if (Mouse.LeftButton != MouseButtonState.Pressed)
        {
            return false;
        }

        bool drag = _moved;
        _moved = true;
        return drag;
    }
}
