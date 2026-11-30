using System.Diagnostics;
using System.Windows;
using System.Windows.Input;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Whether a key is being held down and auto-repeating - the signal the
/// cursor trail and its effects use to stay quiet: one effect burst per
/// repeat (~30 a second) piled up into noise. UI thread only, plain
/// statics, no I/O: written from both key paths, read at frame time.
///
/// WPF keys (letters, j/k/w, chords) carry the real flag,
/// <see cref="KeyEventArgs.IsRepeat"/>. Keys Visual Studio turns into
/// commands (arrows, PageDown) never raise a WPF key-down, so for those the
/// same command arriving again within the system's repeat delay counts as
/// a repeat - with no key-up in between: key-ups do reach the key processor
/// for them, and without that rule two taps of Down 300 ms apart were a
/// "repeat".
///
/// Key-up does not end the run at once. The last repeat's caret report and
/// the scroll it causes come back from nvim a few milliseconds after the
/// release, and read as "not repeating" they flew the trail half the view
/// and fired a burst. The run lingers for a short grace after its last
/// repeat instead; a fresh key-down still ends it immediately.
///
/// Modifier keys are not keys here: a held Ctrl or Shift auto-repeats like
/// any other, and counting it took the effects from Ctrl+Click and
/// Shift+Click.
/// </summary>
internal static class KeyRepeat
{
    private const long Never = long.MinValue / 2;

    // How long a run outlives its last repeat once the key is up: nvim's
    // answer to that repeat is still on its way.
    private const long GraceMs = 150;

    private static long s_repeatAt = Never;
    private static bool s_released;
    private static string? s_command;
    private static long s_commandAt = Never;

    /// <summary>A WPF key went down (VsNeoKeyProcessor.PreviewKeyDown).</summary>
    public static void KeyDown(KeyEventArgs args)
    {
        if (IsModifier(args))
        {
            return;
        }

        s_repeatAt = args.IsRepeat ? Now() : Never;
        s_released = false;
        s_command = null;
    }

    /// <summary>
    /// A key went up (VsNeoKeyProcessor.PreviewKeyUp; command-routed keys
    /// arrive here too). The hold is over: a run that was repeating keeps
    /// only its grace, and the next command starts fresh.
    /// </summary>
    public static void KeyUp(KeyEventArgs args)
    {
        if (IsModifier(args))
        {
            return;
        }

        s_released = true;
        s_command = null;
    }

    /// <summary>
    /// Visual Studio ran a command-routed key (VsNeoCommandFilter). Call it
    /// once per press: two calls for one press read as a repeat.
    /// </summary>
    public static void Command(string keys)
    {
        long now = Now();
        bool repeat = keys == s_command && now - s_commandAt <= DelayMs() + IntervalMs();
        s_command = keys;
        s_commandAt = now;
        s_repeatAt = repeat ? now : Never;
        s_released = false;
    }

    /// <summary>
    /// A key is repeating: the last repeat came less than two repeat
    /// intervals ago (a lost key-up, focus moving away mid-hold, still ends
    /// it on its own), or the key is up and that repeat is within the grace.
    /// </summary>
    public static bool Active =>
        Now() - s_repeatAt < (s_released ? GraceMs : (2 * IntervalMs()) + 50);

    private static bool IsModifier(KeyEventArgs args)
    {
        // Alt arrives as Key.System with the real key in SystemKey.
        switch (args.Key == Key.System ? args.SystemKey : args.Key)
        {
            case Key.LeftCtrl:
            case Key.RightCtrl:
            case Key.LeftShift:
            case Key.RightShift:
            case Key.LeftAlt:
            case Key.RightAlt:
            case Key.LWin:
            case Key.RWin:
                return true;
            default:
                return false;
        }
    }

    // KeyboardSpeed 0..31 is about 2.5..30 repeats a second; KeyboardDelay
    // 0..3 is 250..1000 ms before the first one.
    private static long IntervalMs() => (long)(1000 / (2.5 + (SystemParameters.KeyboardSpeed * 27.5 / 31)));

    private static long DelayMs() => 250L * (SystemParameters.KeyboardDelay + 1);

    private static long Now() => Stopwatch.GetTimestamp() * 1000 / Stopwatch.Frequency;
}
