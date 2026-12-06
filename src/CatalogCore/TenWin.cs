using System.Runtime.InteropServices.JavaScript;
using System.Text.Json;
using BazaarPlusPlus.Game.LiveBuildPanel.Recommendations;

namespace BazaarCatalog;

public static partial class Program
{
    private static TenWinBuildCorpus? tenWinCorpus;
    private static BuildLiveState tenWinLive = BuildLiveState.Empty;
    private static string? tenWinHero;
    private static IReadOnlyList<TenWinBuildMatch> tenWinMatches = [];

    [JSExport]
    public static string OpenTenWin(string corpus, string snapshot)
    {
        var parsed = TenWinBuildCorpus.Parse(corpus) ?? throw new JsonException("Invalid ten-win corpus");
        var live = JsonSerializer.Deserialize<TenWinInput>(snapshot, Json)
            ?? throw new JsonException("Missing ten-win snapshot");
        tenWinCorpus = parsed;
        tenWinHero = live.Hero;
        tenWinLive = BuildLiveState.From(TemplateIds(live.Board), TemplateIds(live.Stash), TemplateIds(live.Shop));
        tenWinMatches = [];
        return JsonSerializer.Serialize(new { parsed.GeneratedAtUtc, parsed.WindowEndUtc, parsed.BuildCount }, Json);
    }

    [JSExport]
    public static string MatchTenWin(string selection)
    {
        var corpus = tenWinCorpus ?? throw new InvalidOperationException("Ten-win panel has not been opened.");
        var selected = JsonSerializer.Deserialize<Guid[]>(selection, Json) ?? [];
        tenWinMatches = corpus.FindBuilds(tenWinHero, selected, tenWinLive);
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

    private sealed record TenWinCard(Guid Id);
    private sealed record TenWinInput(string? Hero, TenWinCard[] Board, TenWinCard[] Stash, TenWinCard[] Shop);
}
