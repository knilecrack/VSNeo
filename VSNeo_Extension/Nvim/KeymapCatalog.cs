using System;
using System.Collections.Generic;

namespace VSNeo_Extension.Nvim;

/// <summary>
/// The mapping tables the companion pushed after the rc loaded, and the
/// prefix matching the which-key popup and the insert-mapping claim read on
/// the key path.
///
/// Split out of NvimStateHub so the matching rules (tokenization, case folding,
/// &lt;Space&gt; spelling) can be tested without the RPC/redraw hub. Zero I/O:
/// readers see whole immutable tables, replaced in one reference store.
/// </summary>
internal sealed class KeymapCatalog
{
    private Table _normal = Table.Empty;
    private Table _visual = Table.Empty;
    private volatile HashSet<string> _insert = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// Is this encoded key ("&lt;Left&gt;", "&lt;C-x&gt;") the lhs of an
    /// insert-mode mapping the user declared? The companion pushes only the
    /// user's own mappings (nvim's defaults are filtered), and only named-key
    /// lhs - so an unconfigured session claims nothing in insert, and a
    /// printable lhs is never here to begin with. Read on the key path: a set
    /// lookup, no I/O.
    /// </summary>
    public bool IsInsertMapped(string keys) => _insert.Contains(keys);

    /// <summary>The mapping table the companion pushed, per mode.</summary>
    public IReadOnlyList<KeymapEntry> KeymapsFor(VimMode mode) => TableFor(mode).Entries;

    /// <summary>
    /// The mappings whose lhs strictly extends <paramref name="prefix"/> (the
    /// keys typed so far, in the same notation the key processor sent them).
    /// Empty when the sequence is complete, unknown, or never started - all
    /// three mean "no hint to show". Allocates only when there is something to
    /// show; the per-keystroke question is <see cref="HasKeymapChildren"/>.
    /// </summary>
    public IReadOnlyList<KeymapEntry> KeymapChildren(VimMode mode, string prefix)
    {
        if (prefix.Length == 0)
        {
            return Array.Empty<KeymapEntry>();
        }

        Table table = TableFor(mode);
        List<KeymapEntry>? result = null;
        for (int m = 0; m < table.Entries.Length; m++)
        {
            if (IsStrictPrefix(prefix, table.Tokens[m]))
            {
                (result ??= new List<KeymapEntry>()).Add(table.Entries[m]);
            }
        }

        return (IReadOnlyList<KeymapEntry>?)result ?? Array.Empty<KeymapEntry>();
    }

    public bool HasKeymapChildren(VimMode mode, string prefix)
    {
        if (prefix.Length == 0)
        {
            return false;
        }

        return TableFor(mode).HasStrictPrefix(prefix);
    }

    /// <summary>Replaces one mode's table wholesale. Called on the RPC read thread.</summary>
    public void Replace(VimMode mode, IReadOnlyList<KeymapEntry> entries)
    {
        var array = new KeymapEntry[entries.Count];
        var tokens = new string[array.Length][];
        for (int i = 0; i < array.Length; i++)
        {
            array[i] = entries[i];
            tokens[i] = SplitKeyTokens(entries[i].Lhs).ToArray();
        }

        var table = new Table(array, tokens);
        if (mode == VimMode.Normal)
        {
            _normal = table;
        }
        else if (mode == VimMode.Visual)
        {
            _visual = table;
        }
    }

    /// <summary>Replaces the insert-mode mapping set. Called on the RPC read thread.</summary>
    public void SetInsert(IEnumerable<string> keys)
    {
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (string key in keys)
        {
            if (!string.IsNullOrEmpty(key))
            {
                set.Add(key);
            }
        }

        _insert = set;
    }

    private Table TableFor(VimMode mode)
    {
        if (mode == VimMode.Normal)
        {
            return _normal;
        }

        if (mode == VimMode.Visual)
        {
            return _visual;
        }

        return Table.Empty;
    }

    /// <summary>
    /// Is the token stream of <paramref name="prefix"/> a strict prefix of a
    /// mapping's pre-split tokens? Walks the prefix token by token against the
    /// stored ones, normalizing as it goes ("&lt;C-W&gt;" vs "&lt;C-w&gt;",
    /// "&lt;Space&gt;" vs a plain space), so nothing is allocated per keystroke
    /// and the two sides cannot drift.
    /// </summary>
    private static bool IsStrictPrefix(string prefix, string[] tokens)
    {
        int t = 0, i = 0;
        while (i < prefix.Length)
        {
            if (t >= tokens.Length || !MatchToken(prefix, ref i, tokens[t]))
            {
                return false;
            }

            t++;
        }

        return t < tokens.Length;
    }

    /// <summary>Consumes one token at <paramref name="i"/> and compares it
    /// against a stored normalized token.</summary>
    private static bool MatchToken(string s, ref int i, string token)
    {
        if (s[i] != '<')
        {
            return token.Length == 1 && token[0] == s[i++];
        }

        int close = s.IndexOf('>', i + 1);
        if (close < 0)
        {
            return token.Length == 1 && token[0] == s[i++]; // a trailing '<' is a literal
        }

        int innerStart = i + 1;
        int innerLength = close - innerStart;
        i = close + 1;

        // The folded space token matches only the "<Space>" spelling.
        if (token.Length == 1)
        {
            return token[0] == ' ' && IsSpaceToken(s, innerStart, innerLength);
        }

        return NamedTokenMatches(s, innerStart, innerLength, token);
    }

    private static bool IsSpaceToken(string s, int innerStart, int innerLength) =>
        innerLength == 5
        && (s[innerStart] == 's' || s[innerStart] == 'S')
        && (s[innerStart + 1] == 'p' || s[innerStart + 1] == 'P')
        && (s[innerStart + 2] == 'a' || s[innerStart + 2] == 'A')
        && (s[innerStart + 3] == 'c' || s[innerStart + 3] == 'C')
        && (s[innerStart + 4] == 'e' || s[innerStart + 4] == 'E');

    /// <summary>Stored named tokens are "&lt;lowered inner&gt;"; compare case-insensitively.</summary>
    private static bool NamedTokenMatches(string s, int innerStart, int innerLength, string token)
    {
        if (token.Length != innerLength + 2 || token[0] != '<' || token[token.Length - 1] != '>')
        {
            return false;
        }

        for (int k = 0; k < innerLength; k++)
        {
            if (token[k + 1] != char.ToLowerInvariant(s[innerStart + k]))
            {
                return false;
            }
        }

        return true;
    }

    /// <summary>
    /// Splits nvim key notation into tokens: "&lt;C-w&gt;f" becomes
    /// {"&lt;c-w&gt;", "f"}. Normalized so the two sides of a comparison cannot
    /// drift apart: "&lt;...&gt;" contents are lowercased (nvim reports
    /// "&lt;C-W&gt;", KeyEncoder produces "&lt;C-w&gt;") and "&lt;Space&gt;"
    /// folds to a plain space (KeyEncoder's named key, nvim's expanded leader).
    /// A trailing "&lt;" with no close is a literal character.
    /// </summary>
    public static List<string> SplitKeyTokens(string keys)
    {
        var tokens = new List<string>();
        int i = 0;
        while (i < keys.Length)
        {
            if (keys[i] == '<')
            {
                int close = keys.IndexOf('>', i + 1);
                if (close < 0)
                {
                    tokens.Add(keys[i].ToString());
                    i++;
                    continue;
                }

                var inner = keys.Substring(i + 1, close - i - 1).ToLowerInvariant();
                tokens.Add(inner == "space" ? " " : "<" + inner + ">");
                i = close + 1;
            }
            else
            {
                tokens.Add(keys[i].ToString());
                i++;
            }
        }

        return tokens;
    }

    /// <summary>
    /// A pushed mapping set: the public entries, each lhs pre-split into
    /// normalized tokens once, and a token trie built from those tokens once.
    /// Immutable after construction; the field reference is swapped whole, so
    /// key-path readers never see a half-built table or index.
    /// </summary>
    private sealed class Table
    {
        public static readonly Table Empty = new Table(
            Array.Empty<KeymapEntry>(), Array.Empty<string[]>());

        public readonly KeymapEntry[] Entries;
        public readonly string[][] Tokens;
        private readonly PrefixNode _root = new PrefixNode();

        public Table(KeymapEntry[] entries, string[][] tokens)
        {
            Entries = entries;
            Tokens = tokens;

            // Build the trie once per table. Every node is a token prefix of at
            // least one mapping; a prefix has children exactly when some
            // mapping is strictly longer than it, which is the old
            // IsStrictPrefix test without scanning the whole table.
            for (int m = 0; m < tokens.Length; m++)
            {
                PrefixNode node = _root;
                string[] mapping = tokens[m];
                for (int t = 0; t < mapping.Length; t++)
                {
                    node = node.GetOrAdd(mapping[t]);
                }
            }
        }

        public bool HasStrictPrefix(string prefix) => _root.HasStrictPrefix(prefix);
    }

    /// <summary>
    /// One trie node: single-character tokens in a char-keyed map (the common
    /// case, allocation-free to look up) and named tokens in a second
    /// char-keyed trie over their normalized inner text, so both kinds walk
    /// the prefix token by token without touching the mapping table.
    /// </summary>
    private sealed class PrefixNode
    {
        private Dictionary<char, PrefixNode>? _plain;
        private NamedNode? _named;

        private bool HasChildren =>
            (_plain != null && _plain.Count > 0) || _named != null;

        public PrefixNode GetOrAdd(string token)
        {
            if (token.Length == 1)
            {
                _plain ??= new Dictionary<char, PrefixNode>();
                if (!_plain.TryGetValue(token[0], out PrefixNode? plainChild) || plainChild == null)
                {
                    plainChild = new PrefixNode();
                    _plain.Add(token[0], plainChild);
                }

                return plainChild;
            }

            _named ??= new NamedNode();
            NamedNode node = _named;
            for (int i = 1; i < token.Length - 1; i++)
            {
                node = node.GetOrAdd(token[i]);
            }

            PrefixNode? child = node.Child;
            if (child == null)
            {
                child = new PrefixNode();
                node.Child = child;
            }

            return child;
        }

        /// <summary>
        /// Walks <paramref name="prefix"/> token by token using the exact
        /// parsing/normalization rules of IsStrictPrefix/MatchToken, then asks
        /// whether any mapping continues past the consumed tokens.
        /// </summary>
        public bool HasStrictPrefix(string prefix)
        {
            if (prefix.Length == 0)
            {
                return false;
            }

            PrefixNode node = this;
            int i = 0;
            while (i < prefix.Length)
            {
                if (prefix[i] != '<')
                {
                    char c = prefix[i++];
                    if (node._plain == null
                        || !node._plain.TryGetValue(c, out PrefixNode? next)
                        || next == null)
                    {
                        return false;
                    }

                    node = next;
                    continue;
                }

                int close = prefix.IndexOf('>', i + 1);
                if (close < 0)
                {
                    if (node._plain == null
                        || !node._plain.TryGetValue('<', out PrefixNode? nextLiteral)
                        || nextLiteral == null)
                    {
                        return false;
                    }

                    node = nextLiteral;
                    i++;
                    continue;
                }

                int innerStart = i + 1;
                int innerLength = close - innerStart;
                if (IsSpaceToken(prefix, innerStart, innerLength))
                {
                    if (node._plain == null
                        || !node._plain.TryGetValue(' ', out PrefixNode? space)
                        || space == null)
                    {
                        return false;
                    }

                    node = space;
                }
                else if (!node.TryNamed(prefix, innerStart, innerLength, out PrefixNode? named)
                         || named == null)
                {
                    return false;
                }
                else
                {
                    node = named;
                }

                i = close + 1;
            }

            return node.HasChildren;
        }

        private bool TryNamed(
            string prefix, int innerStart, int innerLength, out PrefixNode? child)
        {
            NamedNode? node = _named;
            for (int k = 0; k < innerLength && node != null; k++)
            {
                Dictionary<char, NamedNode>? nextByChar = node.Next;
                if (nextByChar == null
                    || !nextByChar.TryGetValue(
                        char.ToLowerInvariant(prefix[innerStart + k]), out NamedNode? next)
                    || next == null)
                {
                    node = null;
                    break;
                }

                node = next;
            }

            PrefixNode? found = node?.Child;
            if (found != null)
            {
                child = found;
                return true;
            }

            child = null;
            return false;
        }

        /// <summary>
        /// The named-token edges: the key is the lowered inner text of a token
        /// ("&lt;C-W&gt;" and "&lt;c-w&gt;" both become "c-w"), kept as a char
        /// trie so lookup matches NamedTokenMatches without allocating a
        /// normalized token string or scanning sibling names.
        /// </summary>
        private sealed class NamedNode
        {
            private Dictionary<char, NamedNode>? _next;

            public Dictionary<char, NamedNode>? Next => _next;

            public PrefixNode? Child { get; set; }

            public NamedNode GetOrAdd(char c)
            {
                _next ??= new Dictionary<char, NamedNode>();
                if (!_next.TryGetValue(c, out NamedNode? next) || next == null)
                {
                    next = new NamedNode();
                    _next.Add(c, next);
                }

                return next;
            }
        }
    }
}
