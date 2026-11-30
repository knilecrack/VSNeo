using System.Diagnostics;
using System.Windows;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Whether a key is being held down and auto-repeating - the signal the
/// cursor trail and its effects use to stay quiet: one effect burst per
/// repeat (~30 a second) piled up into noise. UI thread only, plain
/// statics, no I/O: written from both key paths, read at frame time.
///
/// WPF keys (letters, j/k/w, chords) carry the real flag,
/// <see cref="System.Windows.Input.KeyEventArgs.IsRepeat"/>, and key-up ends
/// the run. Keys Visual Studio turns into commands (arrows, PageDown)
/// never raise a WPF key event, so for those the same command arriving
/// again within the system's repeat delay counts as a repeat.
/// </summary>
internal static class KeyRepeat
{
    private const long Never = long.MinValue / 2;

    private static long s_repeatAt = Never;
    private static string? s_command;
    private static long s_commandAt = Never;

    /// <summary>A WPF key went down (VsNeoKeyProcessor.PreviewKeyDown).</summary>
    public static void KeyDown(bool isRepeat)
    {
        s_repeatAt = isRepeat ? Now() : Never;
        s_command = null;
    }

    /// <summary>A WPF key went up: the hold is over.</summary>
    public static void KeyUp() => s_repeatAt = Never;

    /// <summary>A command-routed key was sent to nvim (VsNeoCommandFilter).</summary>
    public static void Command(string keys)
    {
        long now = Now();
        bool repeat = keys == s_command && now - s_commandAt <= DelayMs() + IntervalMs();
        s_command = keys;
        s_commandAt = now;
        s_repeatAt = repeat ? now : Never;
    }

    /// <summary>
    /// A key is repeating: the last repeat came less than two repeat
    /// intervals ago (a lost key-up, focus moving away mid-hold, still ends
    /// it on its own).
    /// </summary>
    public static bool Active => Now() - s_repeatAt < (2 * IntervalMs()) + 50;

    // KeyboardSpeed 0..31 is about 2.5..30 repeats a second; KeyboardDelay
    // 0..3 is 250..1000 ms before the first one.
    private static long IntervalMs() => (long)(1000 / (2.5 + (SystemParameters.KeyboardSpeed * 27.5 / 31)));

    private static long DelayMs() => 250L * (SystemParameters.KeyboardDelay + 1);

    private static long Now() => Stopwatch.GetTimestamp() * 1000 / Stopwatch.Frequency;
}
