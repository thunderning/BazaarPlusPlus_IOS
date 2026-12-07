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
        var live = JsonSerializer.Deserialize<TenWinInput>(snapshot, Json)
            ?? throw new JsonException("Missing ten-win snapshot");
        tenWinCorpus = parsed;
        tenWinHero = live.Hero;
        tenWinLive = BuildLiveState.From(TemplateIds(live.Board), TemplateIds(live.Stash), TemplateIds(live.Shop));
        var templates = JsonSerializer.Deserialize<Dictionary<Guid, string>>(sizes, Json) ?? new();
        tenWinTemplateSizes = templates.Where(pair => TryFacet(pair.Value, out CardSize _))
            .ToDictionary(pair => pair.Key, pair => Facet<CardSize>(pair.Value));
        tenWinMatches = [];
        return TenWinCorpusInfo(parsed);
    }

    [JSExport]
    public static void UpdateTenWinSnapshot(string snapshot)
    {
        var live = JsonSerializer.Deserialize<TenWinInput>(snapshot, Json)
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
        var selected = JsonSerializer.Deserialize<Guid[]>(selection, Json) ?? [];
        tenWinMatches = corpus.FindBuilds(tenWinHero, selected, tenWinLive,
            includeTiny ? null : build => !build.Layout.Any(item =>
                item.Size is { } span && tenWinTemplateSizes.TryGetValue(item.TemplateId, out var size) &&
                span < BppItemBoardSpan.Resolve(size)));
        return JsonSerializer.Serialize(tenWinMatches.Select(match => new
        {
            id = match.Build.BuildId,
            hits = match.MatchedSelectedCount,
            match.LiveStateScore,
        }), Json);
    }

    [JSExport]
    public static string ViewTenWin(int rank)
    {
        var build = tenWinMatches[rank].Build;
        return JsonSerializer.Serialize(new
        {
            build.Stats,
            cards = build.Layout.OrderBy(card => card.Slot),
        }, Json);
    }

    private static Guid[] TemplateIds(TenWinCard[] cards) => cards.Select(card => card.Id).ToArray();

    private static string TenWinCorpusInfo(TenWinBuildCorpus corpus) =>
        JsonSerializer.Serialize(new { corpus.GeneratedAtUtc, corpus.WindowEndUtc, corpus.BuildCount }, Json);

    private sealed record TenWinCard(Guid Id);
    private sealed record TenWinInput(string? Hero, TenWinCard[] Board, TenWinCard[] Stash, TenWinCard[] Shop);
}
