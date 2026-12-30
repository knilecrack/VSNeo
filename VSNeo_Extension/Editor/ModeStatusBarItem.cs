using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Threading;
using Microsoft.VisualStudio.Shell;
using VSNeo_Extension.Nvim;

namespace VSNeo_Extension.Editor;

/// <summary>
/// The permanent Vim-mode indicator in Visual Studio's status bar: a colored
/// badge ("NORMAL", "INSERT", ...) docked to the far left, where Vim users
/// look for the mode, and visible no matter which view has focus.
///
/// IVsStatusbar has no concept of a permanent region: SetText writes into the
/// transient feedback area, which the shell overwrites with its own "Ready"
/// a heartbeat later. The durable approach is the one every extension with a
/// status-bar presence converges on: the shell's status bar is ordinary WPF
/// in the main window's visual tree, so we find it and add our own element.
/// The transient SetText calls stay for the connect/fallback announcements
/// they were made for.
///
/// Driven by the hub's ModeChanged, not by msg_showmode: the redraw stream's
/// "-- INSERT --" is a message that clears, while the pushed mode is the fact
/// the key path itself routes on - the indicator cannot disagree with what
/// the next keystroke will do.
///
/// Vim's message line lives here too: showcmd ("d2", "\"ay") and messages
/// (":w" results, search counts, errors) sit right of the badges. They used
/// to be a margin under every editor, and that margin appearing on the first
/// key of "dd" or "zz" resized the view - and nvim's window with it - on
/// every operator.
/// </summary>
internal static partial class ModeStatusBarItem
{
    private static Border s_badge = null!;
    private static TextBlock s_text = null!;
    private static Border s_recBadge = null!;
    private static TextBlock s_recText = null!;
    private static TextBlock s_showCmdText = null!;
    private static TextBlock s_messageText = null!;
    private static Border s_messageBadge = null!;
    private static UIElement s_inserted = null!;
    private static object s_host = null!;
    private static NvimStateHub s_subscribedTo = null!;
    private static DispatcherTimer s_retry = null!;

    // The shell's bottom strip can stay unarranged for a long time on a cold
    // start. Scanning the whole visual tree twice a second until then was both
    // wasteful and liable to stall the UI thread. Back off to a slow poll,
    // keeping the original roughly two-minute budget. Failures are still
    // logged at about the old ten-second cadence.
    private const int RetryInitialMs = 500;
    private const int RetryMaxMs = 5000;
    private const int RetryBudgetMs = 120000;
    private const int FailureLogIntervalMs = 10000;
    private static int s_retryDelayMs;
    private static long s_retryStartedTicks;
    private static long s_lastFailureLogTicks;

    /// <summary>UI thread; the package posts here from ReadyChanged.</summary>
    public static void Attach(NvimSession session)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        if (!ReferenceEquals(s_subscribedTo, session.State))
        {
            if (s_subscribedTo != null)
            {
                Unsubscribe(s_subscribedTo);
            }

            session.State.ModeChanged += OnModeChanged;
            session.State.RecordingChanged += OnRecordingChanged;
            session.State.MessageChanged += OnTextChanged;
            session.State.ShowCmdChanged += OnTextChanged;
            s_subscribedTo = session.State;
        }

        if (EnsureItem())
        {
            StopRetry();
            s_inserted.Visibility = Visibility.Visible;
            Render();
        }
        else
        {
            // The package background-loads, which can beat the shell's status
            // bar into existence. Retry with backoff rather than never showing
            // up: repeated full-tree scans are what used to stall startup.
            if (s_retry == null)
            {
                long now = NowTicks();
                s_retryDelayMs = RetryInitialMs;
                s_retryStartedTicks = now;
                s_lastFailureLogTicks = now;
                s_retry = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(s_retryDelayMs) };
                s_retry.Tick += OnRetry;
                s_retry.Start();
            }
        }
    }

    /// <summary>UI thread. Fallback (VS input) shows nothing: a mode readout
    /// while keystrokes bypass nvim would be a lie.</summary>
    public static void Hide()
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        if (s_inserted != null)
        {
            s_inserted.Visibility = Visibility.Collapsed;
        }
    }

    /// <summary>UI thread (package Dispose asserts it).</summary>
    public static void Detach()
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        StopRetry();

        if (s_subscribedTo != null)
        {
            Unsubscribe(s_subscribedTo);
            s_subscribedTo = null!;
        }

        if (s_inserted != null)
        {
            if (s_host is StatusBar bar)
            {
                bar.Items.Remove(s_inserted);
            }
            else if (s_host is Panel panel)
            {
                panel.Children.Remove(s_inserted);
            }

            s_inserted = null!;
            s_host = null!;
            s_badge = null!;
            s_text = null!;
            s_recBadge = null!;
            s_recText = null!;
            s_showCmdText = null!;
            s_messageText = null!;
            s_messageBadge = null!;
        }
    }

    /// <summary>
    /// The theme's status bar text color, live across theme switches. Not
    /// inherited: the strip sits in the row's DockPanel, outside any
    /// StatusBarItem, so it got WPF's default black - unreadable on the
    /// dark and blue status bars.
    /// </summary>
    internal static void StatusBarText(TextBlock text) =>
        text.SetResourceReference(
            TextBlock.ForegroundProperty,
            Microsoft.VisualStudio.PlatformUI.EnvironmentColors.StatusBarDefaultTextBrushKey);

    private static void Unsubscribe(NvimStateHub hub)
    {
        hub.ModeChanged -= OnModeChanged;
        hub.RecordingChanged -= OnRecordingChanged;
        hub.MessageChanged -= OnTextChanged;
        hub.ShowCmdChanged -= OnTextChanged;
    }

    private static void OnRetry(object sender, EventArgs e)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        // Log at about the old ten-second cadence, and only then pay for the
        // diagnostic bottom-chrome walk. The first failure was already logged
        // by Attach's EnsureItem call.
        bool logFailure = Elapsed(s_lastFailureLogTicks, FailureLogIntervalMs);
        if (logFailure)
        {
            s_lastFailureLogTicks = NowTicks();
        }

        // The budget is checked after the attempt, so a last look is always
        // made near the two-minute mark.
        if (EnsureItem(logFailure) || Elapsed(s_retryStartedTicks, RetryBudgetMs))
        {
            StopRetry();
        }
        else if (s_retry != null)
        {
            s_retryDelayMs = Math.Min(s_retryDelayMs * 2, RetryMaxMs);
            // Stop/Start makes the new interval take effect for the next tick
            // regardless of how DispatcherTimer handles an in-handler change.
            s_retry.Stop();
            s_retry.Interval = TimeSpan.FromMilliseconds(s_retryDelayMs);
            s_retry.Start();
        }

        if (s_inserted != null)
        {
            s_inserted.Visibility = Visibility.Visible;
            Render();
        }
    }

    /// <summary>
    /// Locates the status-bar row and pins the badge to its left edge.
    /// False when the shell chrome is not arranged yet; the caller retries.
    ///
    /// The row is found by shape, not by control type: a full-width
    /// DockPanel no taller than a row, hugging the bottom of the main
    /// window. The earlier strategy anchored on the shell's StatusBar -
    /// which turned out to be SccStatusBar, the git-branch item, the only
    /// real StatusBar in the chrome and one that materializes only once a
    /// solution with source control finishes loading. Sessions that
    /// attached before that moment found no StatusBar at all and the badge
    /// never appeared. The row DockPanel, by contrast, exists from window
    /// creation; the 14:49 survey logged its chain as
    /// SccStatusBar &lt; ... &lt; DockPanel(2560x24) &lt; Grid &lt; MainWindow.
    ///
    /// Fallback, for a shell whose bottom row is not a DockPanel: an item
    /// inserted into the leftmost StatusBar, if one exists. Every decision
    /// is logged, because shell chrome differs across VS versions and this
    /// file cannot see the user's screen.
    /// </summary>
    private static bool EnsureItem(bool logFailure = true)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        using var perf = Infrastructure.Perf.Time("ModeStatusBarItem.EnsureItem");
        if (s_inserted != null)
        {
            return true;
        }

        var window = Application.Current?.MainWindow;
        if (window == null)
        {
            return false;
        }

        // Find the host before creating any WPF elements: failed attempts used
        // to allocate the whole strip and throw it away every half second.
        StackPanel? strip = null;
        var bars = new List<StatusBar>();
        try
        {
            var row = FindStatusBarRow(window, bars);
            if (row != null)
            {
                strip = CreateStrip();
                DockPanel.SetDock(strip, Dock.Left);
                row.Children.Insert(0, strip);
                s_inserted = strip;
                s_host = row;
                Infrastructure.Log.Write("mode badge: docked left into the status-bar row ("
                    + (int)row.ActualWidth + "x" + (int)row.ActualHeight + ")");
                return true;
            }
        }
        catch (Exception ex)
        {
            Infrastructure.Log.Write("mode badge: row insertion failed, falling back", ex);
            // The strip may already be parented if the throw came late;
            // the fallback below would then fail with "already a child".
            if (strip != null && strip.Parent is Panel stuck)
            {
                stuck.Children.Remove(strip);
            }

            strip = null;
            // The failed combined walk may have collected only part of the
            // StatusBars; fall back to a fresh StatusBar-only walk, as the old
            // discovery path effectively did after a row-search exception.
            bars.Clear();
            CollectStatusBars(window, bars);
        }

        if (bars.Count == 0)
        {
            if (logFailure)
            {
                Infrastructure.Log.Write("mode badge: no row DockPanel and no StatusBar found: "
                    + DescribeBottomChrome(window));
            }

            return false;
        }

        var leftmost = bars[0];
        double leftmostX = double.MaxValue;
        foreach (var bar in bars)
        {
            try
            {
                var x = bar.TransformToAncestor(window).Transform(new Point(0, 0)).X;
                if (x < leftmostX)
                {
                    leftmostX = x;
                    leftmost = bar;
                }
            }
            catch (InvalidOperationException)
            {
                // Not yet arranged; a retry pass will see it placed.
            }
        }

        var item = new StatusBarItem
        {
            Content = strip ?? CreateStrip(),
            Padding = new Thickness(2, 0, 2, 0),
        };
        leftmost.Items.Insert(0, item);
        s_inserted = item;
        s_host = leftmost;
        Infrastructure.Log.Write("mode badge: inserted as item of "
            + leftmost.GetType().Name + " (fallback)");
        return true;
    }

    /// <summary>
    /// Builds the badge strip and assigns the static fields. Called only once a
    /// host row or StatusBar has been found, so a failed discovery attempt no
    /// longer allocates and discards WPF elements.
    /// </summary>
    private static StackPanel CreateStrip()
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        s_text = new TextBlock
        {
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
        };
        s_badge = new Border
        {
            Child = s_text,
            CornerRadius = new CornerRadius(3),
            Padding = new Thickness(6, 1, 6, 1),
            Margin = new Thickness(4, 0, 0, 0),
            VerticalAlignment = VerticalAlignment.Center,
            Cursor = System.Windows.Input.Cursors.Hand,
            ToolTip = "Click to enable or disable VSNeo",
        };
        s_badge.MouseLeftButtonUp += (_, _) => VSNeo_ExtensionPackage.ToggleEnabled();
        // Macro recording rides beside the mode as its own red badge,
        // noice-style: the one piece of Vim state the mode cannot show.
        s_recText = new TextBlock
        {
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = FrozenBrush(0xF5F5F5),
        };
        s_recBadge = new Border
        {
            Child = s_recText,
            CornerRadius = new CornerRadius(3),
            Padding = new Thickness(6, 1, 6, 1),
            Margin = new Thickness(4, 0, 4, 0),
            VerticalAlignment = VerticalAlignment.Center,
            Background = FrozenBrush(0xB0392E),
            Visibility = Visibility.Collapsed,
        };
        // Vim keeps showcmd's columns reserved, so the message after it
        // does not shift on every key. Text color: see StatusBarText.
        s_showCmdText = new TextBlock
        {
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(8, 0, 0, 0),
            MinWidth = 64,
        };
        // ponytail: fixed cap; tie it to the row's free width if 700px
        // turns out to crowd the shell's own items on narrow windows.
        s_messageText = new TextBlock
        {
            VerticalAlignment = VerticalAlignment.Center,
            MaxWidth = 700,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        // Errors turn this into a red badge like REC's: red text alone was
        // unreadable on the blue and dark status bars. Same padding either
        // way, so an error does not shift the row.
        s_messageBadge = new Border
        {
            Child = s_messageText,
            CornerRadius = new CornerRadius(3),
            Padding = new Thickness(6, 1, 6, 1),
            Margin = new Thickness(0, 0, 8, 0),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var strip = new StackPanel { Orientation = Orientation.Horizontal };
        strip.Children.Add(s_badge);
        strip.Children.Add(s_recBadge);
        StatusBarText(s_showCmdText);
        StatusBarText(s_messageText);
        strip.Children.Add(s_showCmdText);
        strip.Children.Add(s_messageBadge);
        return strip;
    }

    private static void StopRetry()
    {
        if (s_retry != null)
        {
            s_retry.Stop();
            s_retry = null!;
        }
    }

    private static long NowTicks() => Infrastructure.Perf.Now;

    private static bool Elapsed(long sinceTicks, int milliseconds) =>
        Infrastructure.Perf.Ms(sinceTicks, Infrastructure.Perf.Now) >= milliseconds;

    /// <summary>Called on the RPC read thread.</summary>
    private static void OnModeChanged(VimMode mode) => PostRender();

    /// <summary>Called on the RPC read thread.</summary>
    private static void OnRecordingChanged() => PostRender();

    /// <summary>Message or showcmd; called on the RPC read thread.</summary>
    private static void OnTextChanged(string content) => PostRender();

    /// <summary>UI thread: the focused view moved into or out of a floating window.</summary>
    internal static void Refresh() => Render();

    private static void PostRender()
    {
        var dispatcher = s_inserted?.Dispatcher ?? Application.Current?.Dispatcher;
        if (dispatcher == null)
        {
            return;
        }

#pragma warning disable VSTHRD001
        // Fire-and-forget: Render reads the hub state itself and has nothing
        // to report. Decoration priority: this display is not the keystroke
        // response, the hub's cached mode already was. (Normal sits *above*
        // Render in WPF's order, so the badge used to jump ahead of layout.)
        _ = dispatcher.BeginInvoke(Infrastructure.UiPriority.Decoration, new Action(Render));
#pragma warning restore VSTHRD001
    }
}
