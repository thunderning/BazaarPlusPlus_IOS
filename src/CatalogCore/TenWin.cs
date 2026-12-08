using System.Runtime.InteropServices.JavaScript;
using System.Text.Json;
using BazaarPlusPlus.Core.Cards;
using BazaarPlusPlus.Core.Cards.ItemBoards;
using BazaarPlusPlus.Game.LiveBuildPanel.Recommendations;

namespace BazaarCatalog;

public static partial class Program
{
    private static TenWinBuildCorpus? tenWinCorpus;
    private static BuildLiveState tenWinLive = BuildLiveState.Empty;
    private static string? tenWinHero;
    private static IReadOnlyList<TenWinBuildMatch> tenWinMatches = [];
    private static Dictionary<Guid, CardSize> tenWinTemplateSizes = new();

    [JSExport]
    public static string OpenTenWin(string corpus, string snapshot, string sizes)
    {
        var parsed = TenWinBuildCorpus.Parse(corpus) ?? throw new JsonException("Invalid ten-win corpus");
        var live = JsonSerializer.Deserialize(snapshot, CatalogJsonContext.Default.TenWinInput)
            ?? throw new JsonException("Missing ten-win snapshot");
        tenWinCorpus = parsed;
        tenWinHero = live.Hero;
        tenWinLive = BuildLiveState.From(TemplateIds(live.Board), TemplateIds(live.Stash), TemplateIds(live.Shop));
        var templates = JsonSerializer.Deserialize(sizes, CatalogJsonContext.Default.DictionaryGuidString) ?? new();
        tenWinTemplateSizes = templates.Where(pair => TryFacet(pair.Value, out CardSize _))
            .ToDictionary(pair => pair.Key, pair => Facet<CardSize>(pair.Value));
        tenWinMatches = [];
        return TenWinCorpusInfo(parsed);
    }

    [JSExport]
    public static void UpdateTenWinSnapshot(string snapshot)
    {
        var live = JsonSerializer.Deserialize(snapshot, CatalogJsonContext.Default.TenWinInput)
            ?? throw new JsonException("Missing ten-win snapshot");
        tenWinHero = live.Hero;
        tenWinLive = BuildLiveState.From(TemplateIds(live.Board), TemplateIds(live.Stash), TemplateIds(live.Shop));
        tenWinMatches = [];
    }

    [JSExport]
    public static string RefreshTenWin(string corpus)
    {
        var current = tenWinCorpus ?? throw new InvalidOperationException("Ten-win panel has not been opened.");
        var parsed = TenWinBuildCorpus.Parse(corpus) ?? throw new JsonException("Invalid ten-win corpus");
        if (parsed.WindowEndUtc < current.WindowEndUtc || parsed.GeneratedAtUtc <= current.GeneratedAtUtc)
            return "";
        tenWinCorpus = parsed;
        tenWinMatches = [];
        return TenWinCorpusInfo(parsed);
    }

    [JSExport]
    public static string MatchTenWin(string selection, bool includeTiny)
    {
        var corpus = tenWinCorpus ?? throw new InvalidOperationException("Ten-win panel has not been opened.");
        var selected = JsonSerializer.Deserialize(selection, CatalogJsonContext.Default.GuidArray) ?? [];
        tenWinMatches = corpus.FindBuilds(tenWinHero, selected, tenWinLive,
            includeTiny ? null : build => !build.Layout.Any(item =>
                item.Size is { } span && tenWinTemplateSizes.TryGetValue(item.TemplateId, out var size) &&
                span < BppItemBoardSpan.Resolve(size)));
        var output = new TenWinMatchOutput[tenWinMatches.Count];
        for (var i = 0; i < tenWinMatches.Count; i++)
        {
            var match = tenWinMatches[i];
            output[i] = new TenWinMatchOutput(match.Build.BuildId, match.MatchedSelectedCount, match.LiveStateScore);
        }
        return JsonSerializer.Serialize(output, CatalogJsonContext.Default.TenWinMatchOutputArray);
    }

    [JSExport]
    public static string ViewTenWin(int rank)
    {
        var build = tenWinMatches[rank].Build;
        var output = new TenWinViewOutput(build.Stats, build.Layout.OrderBy(card => card.Slot).ToArray());
        return JsonSerializer.Serialize(output, CatalogJsonContext.Default.TenWinViewOutput);
    }

    [JSExport]
    public static void ClearTenWin()
    {
        tenWinCorpus = null;
        tenWinLive = BuildLiveState.Empty;
        tenWinHero = null;
        tenWinMatches = [];
        tenWinTemplateSizes.Clear();
    }

    private static Guid[] TemplateIds(TenWinCard[] cards)
    {
        if (cards.Length == 0) return [];
        var ids = new Guid[cards.Length];
        for (var i = 0; i < cards.Length; i++)
            ids[i] = cards[i].Id;
        return ids;
    }

    private static string TenWinCorpusInfo(TenWinBuildCorpus corpus) =>
        JsonSerializer.Serialize(
            new TenWinCorpusOutput(corpus.GeneratedAtUtc, corpus.WindowEndUtc, corpus.BuildCount),
            CatalogJsonContext.Default.TenWinCorpusOutput);
}
