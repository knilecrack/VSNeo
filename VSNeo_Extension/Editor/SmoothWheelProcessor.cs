using System.ComponentModel.Composition;
using System.Windows;
using System.Windows.Input;
using Microsoft.VisualStudio.Text.Editor;
using Microsoft.VisualStudio.Utilities;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Hands plain wheel notches to <see cref="SmoothScroller.Wheel"/>, so the
/// wheel glides on the same spring as nvim's scrolls (Neovide). Ctrl (zoom)
/// and Shift (horizontal) stay Visual Studio's, as does every notch when
/// animation is off. Creating the processor is bookkeeping only.
/// </summary>
[Export(typeof(IMouseProcessorProvider))]
[Name("VSNeoSmoothWheel")]
[ContentType("text")]
[TextViewRole(PredefinedTextViewRoles.Document)]
internal sealed class SmoothWheelProcessorProvider : IMouseProcessorProvider
{
    public IMouseProcessor GetAssociatedProcessor(IWpfTextView wpfTextView) =>
        new SmoothWheelProcessor(wpfTextView);
}

internal sealed class SmoothWheelProcessor : MouseProcessorBase
{
    private readonly IWpfTextView _view;

    public SmoothWheelProcessor(IWpfTextView view) => _view = view;

    public override void PreprocessMouseWheel(MouseWheelEventArgs e)
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        using var perf = Infrastructure.Perf.Time("SmoothWheelProcessor.PreprocessMouseWheel");
        int lines = SystemParameters.WheelScrollLines;   // -1: a page per notch, left to VS
        if (e.Handled || lines <= 0 || Keyboard.Modifiers != ModifierKeys.None)
        {
            return;
        }

        if (SmoothScroller.For(_view).Wheel(-e.Delta / 120.0 * lines))
        {
            e.Handled = true;
        }
    }
}
