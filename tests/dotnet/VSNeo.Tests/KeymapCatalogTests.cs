using System.Collections.Generic;
using VSNeo_Extension.Nvim;
using Xunit;

namespace VSNeo.Tests;

/// <summary>
/// The mapping tables the which-key popup and the insert-mapping claim read on
/// the key path. Tokenization and prefix matching are the parts that used to
/// live inside NvimStateHub and could only be exercised through the RPC hub.
/// </summary>
public class KeymapCatalogTests
{
    private static KeymapEntry Entry(string lhs, string desc = "") => new(lhs, desc);

    [Fact]
    public void Split_folds_named_keys_and_lowercases_them()
    {
        Assert.Equal(new[] { "<c-w>", "f" }, KeymapCatalog.SplitKeyTokens("<C-w>f"));
        Assert.Equal(new[] { "<c-w>" }, KeymapCatalog.SplitKeyTokens("<C-W>"));
        Assert.Equal(new[] { " " }, KeymapCatalog.SplitKeyTokens("<Space>"));
        Assert.Equal(new[] { " " }, KeymapCatalog.SplitKeyTokens("<space>"));
        Assert.Equal(new[] { "<left>" }, KeymapCatalog.SplitKeyTokens("<Left>"));
        Assert.Equal(new[] { "g", "g" }, KeymapCatalog.SplitKeyTokens("gg"));
        Assert.Equal(new[] { "<" }, KeymapCatalog.SplitKeyTokens("<"));
        Assert.Empty(KeymapCatalog.SplitKeyTokens(string.Empty));
    }

    [Fact]
    public void Replace_swaps_the_whole_table_for_a_mode()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[] { Entry("gg"), Entry("<C-w>f") });

        IReadOnlyList<KeymapEntry> entries = catalog.KeymapsFor(VimMode.Normal);
        Assert.Equal(2, entries.Count);
        Assert.Equal("gg", entries[0].Lhs);
        Assert.Equal("<C-w>f", entries[1].Lhs);
    }

    [Fact]
    public void Children_match_a_prefix_through_normalized_tokens()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[]
        {
            Entry("<C-w>f"),
            Entry("<C-w>v"),
            Entry("<C-w><C-w>"),
            Entry("gg"),
        });

        IReadOnlyList<KeymapEntry> children = catalog.KeymapChildren(VimMode.Normal, "<C-W>");
        Assert.Equal(3, children.Count);
        Assert.All(children, e => Assert.StartsWith("<C-w>", e.Lhs, System.StringComparison.Ordinal));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "<c-w>"));
    }

    [Fact]
    public void Space_prefix_matches_both_spellings()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[] { Entry("<Space>x"), Entry("<Space>y") });

        Assert.Equal(2, catalog.KeymapChildren(VimMode.Normal, "<Space>").Count);
        Assert.Equal(2, catalog.KeymapChildren(VimMode.Normal, " ").Count);
    }

    [Fact]
    public void A_complete_mapping_is_not_a_child()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[] { Entry("<C-w>f") });

        Assert.Empty(catalog.KeymapChildren(VimMode.Normal, "<C-w>f"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "<C-w>f"));
    }

    [Fact]
    public void Unknown_or_empty_prefixes_show_nothing()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[] { Entry("gg") });

        Assert.Empty(catalog.KeymapChildren(VimMode.Normal, "z"));
        Assert.Empty(catalog.KeymapChildren(VimMode.Normal, string.Empty));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "z"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, string.Empty));
    }

    [Fact]
    public void Visual_and_normal_tables_are_separate()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[] { Entry("gg") });
        catalog.Replace(VimMode.Visual, new[] { Entry("y") });

        Assert.Equal("gg", Assert.Single(catalog.KeymapsFor(VimMode.Normal)).Lhs);
        Assert.Equal("y", Assert.Single(catalog.KeymapsFor(VimMode.Visual)).Lhs);
        Assert.Empty(catalog.KeymapsFor(VimMode.OperatorPending));
        Assert.Empty(catalog.KeymapsFor(VimMode.Insert));
    }

    [Fact]
    public void Insert_mappings_are_case_insensitive_and_replaced_whole()
    {
        var catalog = new KeymapCatalog();
        catalog.SetInsert(new[] { "<Left>", string.Empty });

        Assert.True(catalog.IsInsertMapped("<Left>"));
        Assert.True(catalog.IsInsertMapped("<left>"));
        Assert.False(catalog.IsInsertMapped("<Right>"));

        catalog.SetInsert(new[] { "<Down>" });
        Assert.False(catalog.IsInsertMapped("<Left>"));
        Assert.True(catalog.IsInsertMapped("<down>"));
    }

    [Fact]
    public void HasKeymapChildren_distinguishes_exact_shared_and_extended_mappings()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[]
        {
            Entry("g"),
            Entry("gg"),
            Entry("abc"),
            Entry("abd"),
            Entry("abef"),
            Entry("d2w"),
            Entry("d2j"),
            Entry("2j"),
        });

        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "g"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "gg"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "a"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "ab"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "abc"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "abd"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "abe"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "abef"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "abx"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "d"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "d2"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "d2w"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "d2x"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "2"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "2j"));
        Assert.Equal(3, catalog.KeymapChildren(VimMode.Normal, "ab").Count);
        Assert.Single(catalog.KeymapChildren(VimMode.Normal, "g"));
    }

    [Fact]
    public void Prefix_index_normalizes_named_and_space_tokens()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[]
        {
            Entry("<C-w>f"),
            Entry("<C-w>v"),
            Entry("<C-W>z"),
            Entry("<Space>x"),
            Entry(" y"),
        });

        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "<c-w>"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "<C-W>"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "<C-w>f"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "<C-w>q"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "<SPACE>"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, " "));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "<Space>x"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "<Space>q"));
        Assert.Equal(3, catalog.KeymapChildren(VimMode.Normal, "<C-W>").Count);
    }

    [Fact]
    public void Prefix_index_keeps_trailing_literal_angle_and_plain_case_semantics()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[]
        {
            Entry("g<f"),
            Entry("<x"),
        });
        catalog.Replace(VimMode.Visual, new[]
        {
            Entry("Gx"),
            Entry("<G>y"),
        });

        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "g<"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "g<f"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "g<x"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "<"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "<x"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "<C"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Visual, "G"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Visual, "g"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Visual, "<g>"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Visual, "<G>"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Visual, "<g>y"));
    }

    [Fact]
    public void HasKeymapChildren_agrees_with_KeymapChildren_across_edge_cases()
    {
        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, new[]
        {
            Entry("gg"),
            Entry("ggg"),
            Entry("g<f"),
            Entry("<x"),
            Entry("<C-w>f"),
            Entry("<Space>x"),
            Entry(" y"),
            Entry("Gx"),
            Entry("<G>z"),
            Entry("d2w"),
            Entry("2j"),
        });

        string[] prefixes =
        {
            string.Empty,
            "g", "gg", "ggg", "g<", "g<f", "g<g", "g<z",
            "<", "<x", "<X", "<C-w>", "<c-W>", "<C-w>f", "<C-w>q",
            "<Space>", " ", "<SPACE>", "<Space>x", " y",
            "G", "<g>", "<G>", "<G>z",
            "d", "d2", "d2w", "2", "2j", "z",
        };

        foreach (string prefix in prefixes)
        {
            Assert.Equal(
                catalog.KeymapChildren(VimMode.Normal, prefix).Count > 0,
                catalog.HasKeymapChildren(VimMode.Normal, prefix));
        }
    }

    [Fact]
    public void Empty_tables_and_replacements_invalidate_the_prefix_index()
    {
        var catalog = new KeymapCatalog();
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "g"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Visual, "<C-w>"));
        Assert.False(catalog.HasKeymapChildren(VimMode.OperatorPending, "g"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Insert, "g"));

        catalog.Replace(VimMode.Normal, new[] { Entry("gg"), Entry("<C-w>f") });
        catalog.Replace(VimMode.Visual, new[] { Entry("yy") });
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "g"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "<c-w>"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Visual, "y"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Visual, "g"));
        Assert.False(catalog.HasKeymapChildren(VimMode.OperatorPending, "g"));

        catalog.Replace(VimMode.Normal, new[] { Entry("ff") });
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "g"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "<c-w>"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "f"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Visual, "y"));

        catalog.Replace(VimMode.Normal, new KeymapEntry[0]);
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "f"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Visual, "y"));
    }

    [Fact]
    public void Large_prefix_index_agrees_with_the_linear_children_scan()
    {
        var entries = new List<KeymapEntry>();
        for (int i = 0; i < 2000; i++)
        {
            string lhs = "z"
                + (char)('a' + i % 26)
                + (char)('a' + (i / 26) % 26)
                + (char)('a' + (i / 676) % 26);
            entries.Add(Entry(lhs));
        }

        var catalog = new KeymapCatalog();
        catalog.Replace(VimMode.Normal, entries);

        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "z"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "za"));
        Assert.True(catalog.HasKeymapChildren(VimMode.Normal, "zaa"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "zaaa"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "zaad"));
        Assert.False(catalog.HasKeymapChildren(VimMode.Normal, "zzzz"));

        var prefixes = new HashSet<string>();
        foreach (KeymapEntry entry in entries)
        {
            for (int length = 1; length < entry.Lhs.Length; length++)
            {
                prefixes.Add(entry.Lhs.Substring(0, length));
            }
        }

        foreach (string prefix in prefixes)
        {
            Assert.True(catalog.HasKeymapChildren(VimMode.Normal, prefix), prefix);
            Assert.NotEmpty(catalog.KeymapChildren(VimMode.Normal, prefix));
        }

        foreach (KeymapEntry entry in entries)
        {
            Assert.False(catalog.HasKeymapChildren(VimMode.Normal, entry.Lhs), entry.Lhs);
        }
    }
}
