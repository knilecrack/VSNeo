using System;
using System.Diagnostics;
using System.Globalization;
using System.Threading;
using System.Windows.Threading;

namespace VSNeo_Extension.Infrastructure;

/// <summary>
/// Where a keystroke's time goes, written to %TEMP%\vsneo.log.
///
/// Three measurements, all cheap enough to leave on:
/// <list type="bullet">
/// <item>Key to caret - from sending a key to nvim until the caret lands
/// for it: what the user feels. Reported as percentiles every 25 moves.</item>
/// <item>Slow UI handlers - our UI-thread handlers time themselves and log
/// only a run over <see cref="SlowUiMs"/> (a 60 Hz frame), by name. Silence
/// means none of ours was slow.</item>
/// <item>UI stalls - a watchdog posts a no-op to the UI thread every
/// <see cref="ProbeIntervalMs"/> ms at the highest priority and logs when
/// it waited over <see cref="StallMs"/> ms. A stall with no slow handler
/// of ours logged just before it was Visual Studio's own work.</item>
/// </list>
///
/// Timing is Stopwatch ticks and field writes; the log write only happens
/// for a slow event or a full window, and Log itself queues to a
/// background writer, so none of this adds I/O to the UI thread.
/// </summary>
internal static class Perf
{
    private static readonly Stopwatch Clock = Stopwatch.StartNew();

    public static long Now => Clock.ElapsedTicks;

    public static double Ms(long from, long to) => (to - from) * 1000.0 / Stopwatch.Frequency;

    private static string F1(double ms) => ms.ToString("F1", CultureInfo.InvariantCulture);

    // A full (gen2) collection pauses every thread, the UI thread included,
    // and is charged to whatever handler happened to be running. Slow and
    // stall lines say so when one landed inside the measured span: that
    // time was the heap's, not the handler's. A counter read, no allocation.
    private static int Gen2() => GC.CollectionCount(2);

    // Gen0 and gen1 collections pause the UI thread too, and are charged
    // to whichever handler allocated last. Both counters include the gen2
    // runs, so the note names them only when no gen2 landed in the span.
    private static int Ephemeral() => GC.CollectionCount(0);

    private static string GcNote(int gen2Before, int ephemeralBefore)
    {
        int n = Gen2() - gen2Before;
        if (n > 0)
        {
            return " (" + n + " gen2 GC during)";
        }

        n = Ephemeral() - ephemeralBefore;
        return n > 0 ? " (" + n + " gen0/1 GC during)" : "";
    }

    // ---------------------------------------------------------------- key -> caret

    // Written by whichever thread sends a key, consumed on the UI thread.
    private static long s_keySentTicks;

    // UI thread only (CaretLanded runs there).
    private static readonly LatencyStats KeyToCaret = new LatencyStats(25);

    // A key that moved nothing (i, :, a mapping that runs a VS command)
    // leaves its stamp behind; a caret landing this much later was caused
    // by something else and must not be charged to it.
    private const double StaleKeyMs = 1000;

    /// <summary>A key was just sent to nvim. Any thread; one field write.</summary>
    public static void KeySent() => Volatile.Write(ref s_keySentTicks, Now);

    /// <summary>
    /// The caret just moved to a position nvim reported. UI thread. Charges
    /// the time to the latest key sent, once: holding j measures each landing
    /// against the repeat that caused it.
    /// </summary>
    public static void CaretLanded()
    {
        long sent = Interlocked.Exchange(ref s_keySentTicks, 0);
        if (sent == 0)
        {
            return;
        }

        double ms = Ms(sent, Now);
        if (ms > StaleKeyMs)
        {
            return;
        }

        if (KeyToCaret.Add(ms))
        {
            Log.Write("key->caret over 25 moves: " + KeyToCaret.TakeSummary());
        }
    }

    // ---------------------------------------------------------------- slow handlers

    /// <summary>One 60 Hz frame. A UI-thread handler slower than this drops a frame.</summary>
    public const double SlowUiMs = 16;

    /// <summary>
    /// <c>using var perf = Perf.Time("Class.Method");</c> at the top of a
    /// UI-thread handler. A struct, so timing allocates nothing.
    /// </summary>
    public static Scope Time(string name) => new Scope(name);

    internal readonly struct Scope : IDisposable
    {
        private readonly string _name;
        private readonly long _start;
        private readonly int _gen2;
        private readonly int _ephemeral;

        public Scope(string name)
        {
            _name = name;
            _start = Now;
            _gen2 = Gen2();
            _ephemeral = Ephemeral();
        }

        public void Dispose()
        {
            double ms = Ms(_start, Now);
            if (ms >= SlowUiMs)
            {
                Log.Write("slow ui: " + _name + " took " + F1(ms) + " ms" + GcNote(_gen2, _ephemeral));
            }
        }
    }

    // ---------------------------------------------------------------- stall watchdog

    public const int ProbeIntervalMs = 200;
    public const double StallMs = 100;

    private static int s_watchdogStarted;
    private static int s_probeOutstanding;
    private static long s_probeSentTicks;
    private static int s_probeGen2;
    private static int s_probeEphemeral;
    private static Timer? s_watchdog;   // held so the timer is not collected

    /// <summary>
    /// Starts the UI-stall watchdog, once per process. Call with the UI
    /// thread's dispatcher. The probe is posted at Send priority, ahead of
    /// every queued item, so its wait is how long the UI thread was stuck
    /// inside whatever was running - a lower bound, since the stall may have
    /// begun before the probe was posted.
    /// </summary>
    public static void StartWatchdog(Dispatcher dispatcher)
    {
        if (Interlocked.CompareExchange(ref s_watchdogStarted, 1, 0) != 0)
        {
            return;
        }

        Action probe = () =>
        {
            double ms = Ms(Volatile.Read(ref s_probeSentTicks), Now);
            string gc = GcNote(Volatile.Read(ref s_probeGen2), Volatile.Read(ref s_probeEphemeral));
            Volatile.Write(ref s_probeOutstanding, 0);
            if (ms >= StallMs)
            {
                Log.Write("ui stall: UI thread unresponsive for at least " + F1(ms) + " ms" + gc);
            }
        };

        s_watchdog = new Timer(_ =>
        {
            // One probe in flight at a time: while it waits, the stall is
            // still going on, and it is measured when the probe finally runs.
            if (Interlocked.CompareExchange(ref s_probeOutstanding, 1, 0) != 0)
            {
                return;
            }

            Volatile.Write(ref s_probeGen2, Gen2());
            Volatile.Write(ref s_probeEphemeral, Ephemeral());
            Volatile.Write(ref s_probeSentTicks, Now);
            try
            {
#pragma warning disable VSTHRD001 // the priority is the point: Send jumps the queue
                _ = dispatcher.BeginInvoke(DispatcherPriority.Send, probe);
#pragma warning restore VSTHRD001
            }
            catch
            {
                // Dispatcher shut down: VS is closing. Nothing to measure.
                Volatile.Write(ref s_probeOutstanding, 0);
            }
        }, null, ProbeIntervalMs, ProbeIntervalMs);
        StartStallSampler(dispatcher);
    }

    // ---------------------------------------------------------------- stall sampler

    private static int s_beatPending;

    /// <summary>
    /// Debug builds with VSNEO_TRACE_STALLS=1: says what the UI thread was
    /// running during a stall, which the watchdog cannot. A thread of its own
    /// posts a beat at Send priority every 50 ms; one still unanswered after
    /// that has the UI thread's managed stack taken (suspended for the walk
    /// only, named after it resumed) and logged with the stall's length.
    /// Diagnostic only: suspending a thread can deadlock on a lock it holds,
    /// so this never runs unless asked for.
    /// </summary>
    [System.Diagnostics.Conditional("DEBUG")]
    private static void StartStallSampler(Dispatcher dispatcher)
    {
        if (Environment.GetEnvironmentVariable("VSNEO_TRACE_STALLS") != "1")
        {
            return;
        }

        var ui = dispatcher.Thread;
        Action beat = () => Volatile.Write(ref s_beatPending, 0);
        var sampler = new Thread(() =>
        {
            while (!dispatcher.HasShutdownStarted)
            {
                long sent = Now;
                int gen2 = Gen2(), ephemeral = Ephemeral();
                Volatile.Write(ref s_beatPending, 1);
                try
                {
#pragma warning disable VSTHRD001 // the priority is the point: Send jumps the queue
                    _ = dispatcher.BeginInvoke(DispatcherPriority.Send, beat);
#pragma warning restore VSTHRD001
                }
                catch
                {
                    return;
                }

                Thread.Sleep(50);
                if (Volatile.Read(ref s_beatPending) == 0)
                {
                    continue;
                }

                System.Diagnostics.StackTrace? stack = null;
                try
                {
#pragma warning disable CS0618 // Suspend/Resume and StackTrace(Thread): the only in-process way to read another thread's stack
                    ui.Suspend();
                    try
                    {
                        stack = new System.Diagnostics.StackTrace(ui, false);
                    }
                    finally
                    {
                        ui.Resume();
                    }
#pragma warning restore CS0618
                }
                catch
                {
                    // Not suspendable right now: the length is still logged.
                }

                while (Volatile.Read(ref s_beatPending) == 1 && !dispatcher.HasShutdownStarted)
                {
                    Thread.Sleep(5);
                }

                var frames = (stack?.ToString() ?? "   (no stack)").Split(new[] { '\n' }, 31);
                Log.Write("ui stall sample: " + F1(Ms(sent, Now)) + " ms" + GcNote(gen2, ephemeral) + "\n"
                    + string.Join("\n", frames, 0, Math.Min(30, frames.Length)).TrimEnd());
            }
        })
        { IsBackground = true, Name = "VSNeo stall sampler" };
        sampler.Start();
    }
}
