using System.Collections.Generic;

namespace VSNeo_Extension.Editor;

/// <summary>
/// Whole-word occurrences of an identifier, for Shift+Alt+. / Shift+Alt+;
/// started from a plain caret: the word under the caret, matched as Vim's *
/// matches it (\&lt;word\&gt;), never inside a longer identifier. Visual
/// Studio's own commands match text, so CreateDucks also caught
/// ScenarioCreateDucks and CreateDucksAsync. Word characters are letters,
/// digits and _, an identifier's; matching is ordinal. Pure, unit-tested.
/// </summary>
internal static class WholeWordMatches
{
    public static bool IsWordChar(char c) => char.IsLetterOrDigit(c) || c == '_';

    private static bool IsLineBreak(char c) => c == (char)10 || c == (char)13;

    private static bool IsBlank(char c) => c == (char)32 || c == (char)9;

    /// <summary>
    /// The word at <paramref name="offset"/>: the one the character there
    /// belongs to, else the one just before (a caret right after a word).
    /// With <paramref name="star"/> (a normal-mode block caret, which sits on
    /// a character) the fallback is Vim's *: the next word on the line.
    /// False when there is none.
    /// </summary>
    public static bool WordAt(string text, int offset, out int start, out int length, bool star = false)
    {
        start = length = 0;
        int at = offset < text.Length && IsWordChar(text[offset]) ? offset : -1;
        if (at < 0 && star)
        {
            for (int i = offset; i < text.Length && !IsLineBreak(text[i]); i++)
            {
                if (IsWordChar(text[i]))
                {
                    at = i;
                    break;
                }
            }
        }
        else if (at < 0 && offset > 0 && offset <= text.Length && IsWordChar(text[offset - 1]))
        {
            at = offset - 1;
        }

        if (at < 0)
        {
            return false;
        }

        int s = at, e = at + 1;
        while (s > 0 && IsWordChar(text[s - 1]))
        {
            s--;
        }

        while (e < text.Length && IsWordChar(text[e]))
        {
            e++;
        }

        start = s;
        length = e - s;
        return true;
    }

    /// <summary>
    /// Where i_CTRL-W stops on a line, from column <paramref name="col"/>:
    /// blanks first, then a run of word characters or a run of other
    /// non-blanks, as Vim's default 'iskeyword' sees them. Never before the
    /// line's start.
    /// </summary>
    public static int WordBackStart(string line, int col)
    {
        int i = System.Math.Min(col, line.Length);
        while (i > 0 && IsBlank(line[i - 1]))
        {
            i--;
        }

        if (i > 0)
        {
            bool word = IsWordChar(line[i - 1]);
            while (i > 0 && !IsBlank(line[i - 1]) && IsWordChar(line[i - 1]) == word)
            {
                i--;
            }
        }

        return i;
    }

    /// <summary>Start offsets of every whole-word occurrence, in order.</summary>
    public static List<int> All(string text, string word)
    {
        var found = new List<int>();
        if (word.Length == 0)
        {
            return found;
        }

        for (int i = text.IndexOf(word, System.StringComparison.Ordinal); i >= 0;
             i = text.IndexOf(word, i + 1, System.StringComparison.Ordinal))
        {
            if (IsWhole(text, i, word.Length))
            {
                found.Add(i);
            }
        }

        return found;
    }

    /// <summary>
    /// The first whole-word occurrence starting after <paramref name="after"/>,
    /// wrapping to the top, that is not in <paramref name="taken"/>; -1 when
    /// every occurrence is taken.
    /// </summary>
    public static int Next(string text, string word, int after, ICollection<int> taken)
    {
        var all = All(text, word);
        foreach (int i in all)
        {
            if (i > after && !taken.Contains(i))
            {
                return i;
            }
        }

        foreach (int i in all)
        {
            if (i <= after && !taken.Contains(i))
            {
                return i;
            }
        }

        return -1;
    }

    private static bool IsWhole(string text, int start, int length) =>
        (start == 0 || !IsWordChar(text[start - 1]))
        && (start + length >= text.Length || !IsWordChar(text[start + length]));
}
