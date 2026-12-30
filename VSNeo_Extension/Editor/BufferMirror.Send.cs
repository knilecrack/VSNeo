using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.Shell;
using Microsoft.VisualStudio.Text;
using VSNeo_Extension.Infrastructure;
using VSNeo_Extension.Nvim;

namespace VSNeo_Extension.Editor;

// Visual Studio to nvim: spans out, the prime, and telling our own echoes apart.
internal sealed partial class BufferMirror
{
    private readonly HashSet<long> _selfInflictedTicks = new HashSet<long>();

    /// <summary>The highest changedtick known to have been caused by us.</summary>
    private long _selfTick;

    /// <summary>
    /// Follows one write to completion and records the changedtick it produced.
    ///
    /// Counting echo *arrivals* was the bug behind nvim's edits being reverted: a
    /// write that changes nothing, or that nvim rejects, delivers no event at all,
    /// so the tally never came back down and the next genuine edit was swallowed
    /// as though it were ours. The drift check then resent Visual Studio's copy
    /// and undid it - a deleted line reappearing.
    ///
    /// A request always completes, success or failure, so counting those cannot
    /// leak. And the tick it leaves behind identifies our own work exactly, which
    /// no amount of counting can.
    ///
    /// async void on purpose: the edit path fires this and forgets it - the key
    /// path must never wait on a round trip - and TrackWriteAsync catches and
    /// logs every fault.
    /// </summary>
#pragma warning disable VSTHRD100

    // A VS-side undo replays a whole insert session as several primitive
    // changes, each raising Changed synchronously. Sending one RPC per change
    // paid several frame encodes, pipe writes and round trips from the UI
    // thread. UndoRedo brackets the replay so the changes can go as one
    // apply_spans call, in the exact order they happened.
    private int _undoBatchDepth;              // UI thread only
    private bool _undoBatchWholeBuffer;       // UI thread only

    // 1 from the first held change until the batch is on the wire; read by
    // Verify on the thread pool. Visual Studio's text is ahead of nvim by
    // design for that long, and a drift check landing inside it resent the
    // whole buffer, undo included - the batch's spans then applied on top.
    private int _undoBatching;
    private readonly List<PendingChange> _undoBatch = new List<PendingChange>();

    private readonly struct PendingChange(ITextSnapshot before, ITextChange change)
    {
        public readonly ITextSnapshot Before = before;
        public readonly ITextChange Change = change;
    }

    /// <summary>UI thread: hold mirror writes until EndUndoBatch.</summary>
    internal void BeginUndoBatch()
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        if (_undoBatchDepth++ == 0)
        {
            // The held writes count as in flight from here: an nvim edit
            // arriving mid-undo carries pre-undo line numbers and must be
            // parked, exactly as it was when each change sent its own write.
            Interlocked.Increment(ref _inFlight);
            Volatile.Write(ref _undoBatching, 1);
            _undoBatchWholeBuffer = false;
            _undoBatch.Clear();
        }
    }

    /// <summary>
    /// UI thread: send the changes collected by an undo as one apply_spans
    /// batch. Each event's changes are reversed within the event, while events
    /// stay chronological, so nvim walks the same snapshots VS did.
    /// </summary>
    internal void EndUndoBatch()
    {
        Microsoft.VisualStudio.Shell.ThreadHelper.ThrowIfNotOnUIThread();
        if (_undoBatchDepth == 0 || --_undoBatchDepth > 0)
        {
            return;
        }

        try
        {
            using var perf = Perf.Time("BufferMirror.SendUndoBatch");
            long buf = Handle;
            if (_disposed || buf < 0)
            {
                _undoBatch.Clear();
            }
            else if (_undoBatchWholeBuffer)
            {
                _undoBatch.Clear();
                ReplaceAll(buf, _buffer.CurrentSnapshot);
                ScheduleVerify();
            }
            else
            {
                FlushUndoSpans(buf);
            }
        }
        finally
        {
            Volatile.Write(ref _undoBatching, 0);

            // After the batch's own write raised the count (TrackWrite does
            // so synchronously), so the count never touches zero in between.
            if (Interlocked.Decrement(ref _inFlight) == 0)
            {
                ReleaseParked();
            }
        }
    }

    /// <summary>The spans collected so far, as one apply_spans call. UI thread.</summary>
    private void FlushUndoSpans(long buf)
    {
        if (_undoBatch.Count == 0)
        {
            return;
        }

        // The frame is written synchronously inside TrackWrite below, so this
        // copy can be detached before the undo goes on collecting.
        PendingChange[] changes = _undoBatch.ToArray();
        _undoBatch.Clear();
        bool dirty = IsDirty;
        TrackWrite(buf, () => _session.ExecLuaAsync(
            "return vsneo.apply_spans(...)",
            w =>
            {
                w.WriteArrayHeader(3);
                w.WriteInt64(buf);
                w.WriteArrayHeader(changes.Length);
                foreach (PendingChange change in changes)
                {
                    WriteSpan(w, change.Before, change.Change);
                }

                w.WriteValue(dirty);
            }));
        ScheduleVerify();
    }

    private async void TrackWrite(long buf, Func<Task<object?>> issue) =>
        await TrackWriteAsync(buf, issue).ConfigureAwait(false);
#pragma warning restore VSTHRD100

    /// <summary>
    /// <paramref name="issue"/> sends the write and yields the changedtick it
    /// left behind, in the same reply (vsneo.apply_spans / set_all_lines).
    /// That used to be a second request after the write completed - two round
    /// trips per typed character. The reply is either the tick itself or
    /// apply_spans' [tick, failedCount, firstError].
    ///
    /// The in-flight count goes up before the write is issued, not after:
    /// the write's own lines event can never beat the count now.
    /// </summary>
    private async Task TrackWriteAsync(
        long buf, Func<Task<object?>> issue)
    {
        Interlocked.Increment(ref _inFlight);
        Log.Key("track+ buffer " + buf
            + " inFlight " + Volatile.Read(ref _inFlight));

        // A steady stream of writes keeps parked events parked - the same
        // "never apply over text the editor is still changing" rule the
        // drop used to enforce. Bounded only by this log line, so a soak
        // shows whether any nvim edit waits noticeably long.
        lock (_parked)
        {
            if (_parked.Count > 0 && Environment.TickCount - _parkedSince > 300)
            {
                Log.Write("nvim edits parked for " + (Environment.TickCount - _parkedSince)
                          + " ms behind writes on buffer " + buf + " (" + _parked.Count + " parked)");
            }
        }

        try
        {
            var reply = await issue().ConfigureAwait(false);

            object? tick = reply;
            if (reply is object[] parts && parts.Length >= 1)
            {
                tick = parts[0];
                if (parts.Length >= 3 && ToLong(parts[1]) > 0)
                {
                    Log.Write("span rejected on buffer " + buf + " (" + parts[1]
                              + " of the batch): " + NvimStateHub.AsString(parts[2]!));
                }
            }

            RecordSelfTick(Convert.ToInt64(tick ?? (object)0L));
            Log.Key("track- buffer " + buf + " tick " + tick
                + " selfTick " + Volatile.Read(ref _selfTick));
        }
        catch (Exception ex)
        {
            // A rejected write is ordinary while the two are momentarily out of
            // step, and self-correcting. What must not happen is the count
            // staying up, so this lives above the finally rather than instead.
            Log.Write("span rejected on buffer " + buf, ex);
        }
        finally
        {
            // Zero means every write's tick is recorded (RecordSelfTick ran
            // above, before this): what was parked can now be told apart.
            if (Interlocked.Decrement(ref _inFlight) == 0)
            {
                ReleaseParked();
            }
        }
    }

    /// <summary>
    /// Whole-buffer replace plus its changedtick, one round trip. The lines
    /// are encoded straight off the snapshot into the frame - no string
    /// per line, no lines array: on a 10K-line file that is the difference
    /// between priming with zero line allocations and with ten thousand.
    /// </summary>
    private Task<object?> SetAllLinesAsync(long buf, ITextSnapshot snapshot) =>
        _session.ExecLuaAsync(
            "return vsneo.set_all_lines(...)",
            w =>
            {
                w.WriteArrayHeader(3);
                w.WriteInt64(buf);
                w.WriteSnapshotLines(snapshot);
                w.WriteValue(IsDirty);
            });

    // ---- 'modified' follows Visual Studio's dirty state -------------------
    //
    // nvim's 'modified' is what a statusline's %m (and any plugin) reads, and
    // left alone it lied: the prime is a buffer write, so every mirrored file
    // read [+] from the start, and only nvim's own :w (the BufWriteCmd)
    // cleared it - Ctrl+S, File.Save and auto-save never did. Visual Studio
    // owns the file, so its dirty flag is the truth: every write carries it
    // (apply_spans' and set_all_lines' third argument), and every change of
    // it is sent. The writes must carry it, not only the event: Visual Studio
    // raises DirtyStateChanged from ChangedHighPriority, ahead of the edit's
    // own send, so an edit that makes the document clean again (undo back to
    // the save point) cleared 'modified' and then set it with its spans - and
    // a reload of a clean file raises no event at all.

    /// <summary>The document's dirty flag; false for buffers with no document.</summary>
    private bool IsDirty =>
        _buffer.Properties.TryGetProperty(typeof(ITextDocument), out ITextDocument document)
        && document.IsDirty;

    private ITextDocument? _document;

    private void WatchDirtyState()
    {
        if (_buffer.Properties.TryGetProperty(typeof(ITextDocument), out ITextDocument document))
        {
            _document = document;
            document.DirtyStateChanged += OnDirtyStateChanged;
        }
    }

    private void UnwatchDirtyState()
    {
        if (_document != null)
        {
            _document.DirtyStateChanged -= OnDirtyStateChanged;
            _document = null;
        }
    }

    /// <summary>
    /// Save, edit, auto-save, reload. Before the buffer exists there is
    /// nothing to tell: the prime carries the state.
    /// </summary>
    private void OnDirtyStateChanged(object sender, EventArgs e)
    {
        long buf = Handle;
        if (buf < 0 || _disposed)
        {
            return;
        }

        _ = _session.RequestAsync("nvim_exec_lua", "vsneo.set_modified(...)", new object[] { buf, IsDirty })
            .ContinueWith(
                t => { _ = t.Exception; },
                CancellationToken.None,
                TaskContinuationOptions.OnlyOnFaulted,
                TaskScheduler.Default);
    }

    private void RecordSelfTick(long tick)
    {
        long current;
        while ((current = Volatile.Read(ref _selfTick)) < tick &&
               Interlocked.CompareExchange(ref _selfTick, tick, current) != current)
        {
        }
    }

    /// <summary>
    /// True when this event is certainly our own work: a tick at or below the
    /// highest we caused. Above it with a write still unconfirmed the event is
    /// ambiguous and OnRemoteLines parks it (see ReleaseParked); with nothing
    /// in flight, nvim did it.
    /// </summary>
    private bool IsOwnEcho(long tick) =>
        tick > 0 && tick <= Volatile.Read(ref _selfTick);

    private static int Clamp(int value, int low, int high) =>
        value < low ? low : (value > high ? high : value);

    private static long ToLong(object o)
    {
        try
        { return o == null ? -1 : Convert.ToInt64(o); }
        catch { return -1; }
    }

    /// <summary>
    /// This document's nvim buffer, or -1 until it has been created. Read from
    /// the edit path, which must never wait on the creation round trip: an edit
    /// arriving that early is covered by the priming that follows it.
    /// </summary>
    private long Handle => Volatile.Read(ref _handle);

    private async Task PrimeAsync(long buf)
    {
        // A retired mirror must not fill nvim's buffer from a text buffer
        // Visual Studio has dropped (a document closed mid-creation).
        if (buf < 0 || _disposed)
        {
            return;
        }

        // Attach first, then fill, so the fill's own event is seen and its tick
        // recorded as ours. Filling first leaves nvim's copy at a tick we never
        // learned about, and the first event after it looks like nvim's work.
        //
        // send_buffer false: we only want to be told that something changed, not
        // handed the contents. Verify decides whether it actually matters.
        // Attach refuses an unloaded buffer (a quickfix entry, a :bd), and a
        // refused attach means no lines event ever comes: motions still
        // work, operators silently do nothing. Loaded first, on every path.
        await _session.RequestAsync(
            "nvim_exec_lua", "vsneo.ready_buffer(...)", new object[] { buf })
            .ConfigureAwait(false);
        var attached = await _session.RequestAsync(
            "nvim_buf_attach", buf, false, new Dictionary<string, object>())
            .ConfigureAwait(false);
        if (attached is false)
        {
            Log.Write("nvim_buf_attach refused buffer " + buf + " - nvim's edits will not reach "
                      + (_filePath ?? "<unnamed>"));
        }

        var snapshot = _buffer.CurrentSnapshot;
        Log.Write("priming buffer " + buf + " with " + snapshot.LineCount
                  + " lines (" + (_filePath ?? "<unnamed>") + ")");
        await TrackWriteAsync(buf, () => SetAllLinesAsync(buf, snapshot))
            .ConfigureAwait(false);

        // Only after this can an nvim event be a genuine edit rather than our
        // own prime echo; OnRemoteLines gates on it.
        Volatile.Write(ref _hasPrimed, 1);

        // The prime replaced every line, and nvim's manual folds went with
        // them (the companion forgot its agreed regions in set_all_lines).
        // Nothing else resends the regions after a reload - no edit, no
        // document switch - so the fold synchronizer is told to push them
        // again. Verify's drift repair does the same.
        NotifyPrimed();
    }

    private void NotifyPrimed()
    {
        try
        { Primed?.Invoke(_buffer); }
        catch (Exception ex) { Log.Write("Primed handler threw", ex); }
    }

    /// <summary>
    /// A mirror finished priming nvim's buffer from this text buffer. Raised
    /// off the UI thread (the RPC reply's continuation); subscribers hop.
    /// Static: the fold synchronizer is one MEF part, mirrors are many.
    /// </summary>
    internal static event Action<ITextBuffer>? Primed;

    /// <summary>
    /// Past this many separate spans, the whole buffer goes instead. The spans
    /// travel as one call, so the cost is nvim's: one change event each. High
    /// on purpose: a whole-buffer write throws every extmark in nvim's copy to
    /// one place, its own multiple cursors among them, and typing at more
    /// carets than this was such a write per key. vsneo.multi_caret's cap is
    /// the same number.
    /// </summary>
    private const int MaxSpansPerEdit = 1000;

    private void OnBufferChanged(object sender, TextContentChangedEventArgs e)
    {
        if (_disposed || !_session.IsReady)
        {
            return;
        }

        if (IsEchoOfOurOwnApply(e))
        {
            return;
        }

        if (e.Changes.Count == 0)
        {
            return;
        }

        // An edit landing before the buffer exists needs no span: the priming
        // that follows creation sends the current text in full anyway.
        long buf = Handle;
        if (buf < 0)
        {
            return;
        }

        if (_undoBatchDepth > 0)
        {
            if (_undoBatchWholeBuffer)
            {
                return;
            }

            // One event past the cap is a whole-buffer write, as outside an
            // undo; the undo's end sends the final text once.
            if (e.Changes.Count > MaxSpansPerEdit)
            {
                _undoBatchWholeBuffer = true;
                _undoBatch.Clear();
                return;
            }

            // The cap is per call, not per undo: many small steps (an insert
            // at a hundred carets, undone) go as several span batches. One
            // whole-buffer write instead moved nvim's marks and dropped its
            // folds until the resync.
            if (_undoBatch.Count + e.Changes.Count > MaxSpansPerEdit)
            {
                FlushUndoSpans(buf);
            }

            for (int i = e.Changes.Count - 1; i >= 0; i--)
            {
                _undoBatch.Add(new PendingChange(e.Before, e.Changes[i]));
            }

            return;
        }

        if (e.Changes.Count > MaxSpansPerEdit)
        {
            ReplaceAll(buf, e.After);
            return;
        }

        Log.Key("sending VS edit on buffer " + buf + ": "
            + e.Changes.Count + " span(s) (mirror " + GetHashCode() + ")");

        // Reverse order matters. Visual Studio reports every change against the
        // *old* snapshot, but each nvim_buf_set_text shifts everything after it.
        // Applying from the last span backwards leaves the earlier offsets still
        // valid, so none of them have to be recomputed.
        //
        // One call for the whole batch: every span lands and the changedtick
        // comes back in the same reply (vsneo.apply_spans). The tick after
        // the last span is at or above every span's own, and RecordSelfTick
        // keeps the max, so the echo guard sees exactly what per-span
        // tracking would have given it - with one round trip instead of N+1.
        //
        // The batch is written straight into the frame: building it as
        // object[] first cost an array per span and four boxed ints, per
        // typed character. The write itself runs synchronously inside
        // ExecLuaAsync's send - before the first await - so capturing the
        // change event is not a lifetime hazard.
        // Read here, not inside the delegate: the event's own snapshot of it.
        bool dirty = IsDirty;
        TrackWrite(buf, () => _session.ExecLuaAsync(
            "return vsneo.apply_spans(...)",
            w =>
            {
                w.WriteArrayHeader(3);
                w.WriteInt64(buf);
                w.WriteArrayHeader(e.Changes.Count);
                for (int i = e.Changes.Count - 1; i >= 0; i--)
                {
                    WriteSpan(w, e.Before, e.Changes[i]);
                }

                w.WriteValue(dirty);
            }));

        ScheduleVerify();
    }

    /// <summary>
    /// Translates one VS change into nvim_buf_set_text's arguments, written
    /// straight into the frame. Rows are 0-based and columns are UTF-8 byte
    /// offsets, so every column goes through ColumnMapper.
    /// </summary>
    private static void WriteSpan(MsgPackWriter w, ITextSnapshot before, ITextChange change)
    {
        var startLine = before.GetLineFromPosition(change.OldPosition);
        var endLine = before.GetLineFromPosition(change.OldEnd);

        int startCol = ColumnMapper.CharToByte(
            startLine, change.OldPosition - startLine.Start.Position);
        int endCol = ColumnMapper.CharToByte(
            endLine, change.OldEnd - endLine.Start.Position);

        SpanEncoder.WriteSpan(w,
            startLine.LineNumber, startCol,
            endLine.LineNumber, endCol,
            change.NewText);
    }

    private void ReplaceAll(long buf, ITextSnapshot snapshot)
    {
        TrackWrite(buf, () => SetAllLinesAsync(buf, snapshot));
    }

    internal void RecordSelfInflicted(long changedTick)
    {
        lock (_selfInflictedTicks)
        {
            _selfInflictedTicks.Add(changedTick);
        }
    }

    private bool IsEchoOfOurOwnApply(TextContentChangedEventArgs e)
    {
        if (e.EditTag is string tag && tag == "VSNeo")
        {
            return true;
        }

        return false;
    }
}
