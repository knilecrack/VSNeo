using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Microsoft.VisualStudio;
using Microsoft.VisualStudio.Shell;
using Microsoft.VisualStudio.Shell.Interop;
using Microsoft.VisualStudio.TextManager.Interop;

namespace VSNeo.Seeky;

/// <summary>
/// Adds Visual Studio bookmarks (the ones Edit.ToggleBookmark makes and the
/// Bookmark Window lists) at file lines, for documents open or not.
///
/// Visual Studio has no public call for "bookmark this line of that file".
/// Its own Bookmark All (IVsFindTarget.MarkSpan) asks the text manager for
/// its bookmark manager and calls CreateItem with the buffer; this does the
/// same. Both interfaces are private to Visual Studio, so they are declared
/// here by IID with only their first vtable slot, the one used, and every
/// failure is reported instead of thrown: a Visual Studio that moved them
/// loses this export, nothing else.
///
/// A file that is not open is loaded through an invisible editor - no tab,
/// no window - which is why an export is capped
/// (<see cref="SeekyBookmarkExport.Cap"/>): each load runs on the UI thread.
/// </summary>
internal static class SeekyBookmarks
{
    [ComImport]
    [Guid("F584B25E-AC79-48AC-933F-CF285F8882A4")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPrivateTextManager
    {
        [PreserveSig]
        int GetBookmarkManager([MarshalAs(UnmanagedType.Interface)] out IBookmarkManager manager);
    }

    [ComImport]
    [Guid("D9F127B8-5D54-418c-9399-E3A2D850D983")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IBookmarkManager
    {
        /// <param name="line">0-based.</param>
        /// <param name="id">-1: Visual Studio numbers and names it (Bookmark1, ...).</param>
        [PreserveSig]
        int CreateItem(
            int line,
            [MarshalAs(UnmanagedType.Interface)] IVsTextLines buffer,
            [MarshalAs(UnmanagedType.LPWStr)] string moniker,
            int id,
            [MarshalAs(UnmanagedType.IUnknown)] out object item);
    }

    /// <summary>
    /// Bookmarks each target's line. Returns how many were added;
    /// <paramref name="alreadyThere"/> counts lines that had a bookmark,
    /// <paramref name="failed"/> files that could not be loaded or marked.
    /// Throws only when Visual Studio's bookmark manager cannot be reached at
    /// all. UI thread.
    /// </summary>
    internal static int Add(IReadOnlyList<SeekyBookmarkExport.Target> targets, out int alreadyThere, out int failed)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        alreadyThere = 0;
        failed = 0;

        if (Package.GetGlobalService(typeof(SVsTextManager)) is not IPrivateTextManager textManager
            || textManager.GetBookmarkManager(out IBookmarkManager manager) != VSConstants.S_OK
            || manager is null)
        {
            throw new NotSupportedException("this Visual Studio does not expose its bookmark manager");
        }

        if (Package.GetGlobalService(typeof(SVsInvisibleEditorManager)) is not IVsInvisibleEditorManager editors)
        {
            throw new NotSupportedException("no invisible editor manager");
        }

        int added = 0;
        foreach (SeekyBookmarkExport.Target target in targets)
        {
            try
            {
                if (AddOne(manager, editors, target))
                {
                    added++;
                }
                else
                {
                    alreadyThere++;
                }
            }
            catch (Exception ex)
            {
                failed++;
                SeekyLog.Error($"Bookmark at {target.Path}:{target.Line} failed", ex);
            }
        }

        return added;
    }

    /// <summary>False when the line already has a bookmark.</summary>
    private static bool AddOne(
        IBookmarkManager manager, IVsInvisibleEditorManager editors, SeekyBookmarkExport.Target target)
    {
        ThreadHelper.ThrowIfNotOnUIThread();

        // An open document hands back its own buffer; a closed one is loaded
        // without a window and let go again below. The bookmark outlives the
        // buffer, as it does when a bookmarked document is closed by hand.
        ErrorHandler.ThrowOnFailure(editors.RegisterInvisibleEditor(
            target.Path, null, (uint)_EDITORREGFLAGS.RIEF_ENABLECACHING, null, out IVsInvisibleEditor editor));
        IntPtr data = IntPtr.Zero;
        try
        {
            Guid textLines = typeof(IVsTextLines).GUID;
            ErrorHandler.ThrowOnFailure(editor.GetDocData(0, ref textLines, out data));
            var buffer = (IVsTextLines)Marshal.GetObjectForIUnknown(data);

            ErrorHandler.ThrowOnFailure(buffer.GetLineCount(out int lineCount));
            int line = Math.Max(0, Math.Min(target.Line - 1, lineCount - 1));
            if (HasBookmark(buffer, line))
            {
                return false;
            }

            ErrorHandler.ThrowOnFailure(manager.CreateItem(line, buffer, target.Path, -1, out _));
            return true;
        }
        finally
        {
            if (data != IntPtr.Zero)
            {
                Marshal.Release(data);
            }

            Marshal.ReleaseComObject(editor);
        }
    }

    private static bool HasBookmark(IVsTextLines buffer, int line)
    {
        ThreadHelper.ThrowIfNotOnUIThread();
        if (buffer.GetLengthOfLine(line, out int length) != VSConstants.S_OK
            || buffer.EnumMarkers(line, 0, line, length, (int)MARKERTYPE.MARKER_BOOKMARK,
                   (uint)ENUMMARKERFLAGS.EM_DEFAULT, out IVsEnumLineMarkers markers) != VSConstants.S_OK
            || markers is null)
        {
            return false;
        }

        return markers.GetCount(out int count) == VSConstants.S_OK && count > 0;
    }
}
