using System.Globalization;
using System.Runtime.InteropServices.JavaScript;
using System.Runtime.Versioning;
using System.Text.Json;
using BazaarPlusPlus.Core.Cards;
using BazaarPlusPlus.Game.CollectionPanel;
using BazaarPlusPlus.Game.CollectionPanel.Data;
using BazaarPlusPlus.Game.CollectionPanel.Sources;
using BazaarPlusPlus.Game.CollectionPanel.Tooltips;
using BazaarPlusPlus.Game.ItemEnchantPreview;
using BazaarPlusPlus.Localization;

[assembly: SupportedOSPlatform("browser")]

namespace BazaarCatalog;

public static partial class Program
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private static CatalogSession? session;

    public static void Main()
    {
        CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("zh-CN");
        CultureInfo.CurrentUICulture = CultureInfo.CurrentCulture;
        L.Install(() => "zh-CN", () => BppChineseLocaleMode.Mainland);
    }

    [JSExport]
    public static string Open(string json, string preference)
    {
        session = new CatalogSession(json, preference);
        return session.Open();
    }

    [JSExport]
    public static string Update(string action, string value) => Session.Update(action, value);

    [JSExport]
    public static string Refresh(string json) => Session.Refresh(json);

    [JSExport]
    public static string Reopen() => Session.Reopen();

    [JSExport]
    public static string Detail(string json)
    {
        var card = JsonSerializer.Deserialize<DetailInput>(json, Json) ?? throw new JsonException("Missing card details");
        var starting = card.Preview.Take(1).ToArray();
        var details = new
        {
            effects = MergeEffects(card.Preview),
            cooldown = MergeStat(card.Preview, tier => tier.Cooldown is > 0 ? tier.Cooldown / 1000 : null),
            ammo = MergeStat(card.Preview, tier => tier.Ammo is > 0 ? tier.Ammo : null),
            starting = new
            {
                effects = MergeEffects(starting),
                cooldown = MergeStat(starting, tier => tier.Cooldown is > 0 ? tier.Cooldown / 1000 : null),
                ammo = MergeStat(starting, tier => tier.Ammo is > 0 ? tier.Ammo : null),
            },
            hasHigherTier = card.Preview.Length > 1,
            enchantments = card.Enchantments.OrderBy(entry =>
                TryFacet(entry.Key, out CardEnchantment type) ? (int)type : int.MaxValue).Select(entry => new
            {
                name = entry.Key,
                color = "#" + ItemEnchantPreviewText.ColorHex(entry.Key),
                effects = MergeEffects(entry.Value),
            }).Where(entry => entry.effects.Length > 0),
        };
        return JsonSerializer.Serialize(details, Json);
    }

    [JSExport]
    public static string Close() => Session.Close();

    private static CatalogSession Session =>
        session ?? throw new InvalidOperationException("Catalog has not been opened.");

    private sealed class CatalogSession
    {
        private IReadOnlyList<CollectionCardVm> cards = [];
        private readonly Grid grid = new();
        private readonly Preference preference;
        private CollectionViewState view;
        private Dictionary<Guid, Identity> identities = new();

        public CatalogSession(string json, string savedHero)
        {
            SetCards(json);
            preference = new Preference(savedHero);
            view = CreateView();
        }

        private CollectionViewState CreateView() => new(grid,
            new EmbeddedCollectionSourceCatalog(CollectionPanelHeroPreference.IsSupportedHero), new NoDayTier(), preference);

        public string Reopen()
        {
            view = CreateView();
            return Open();
        }

        public string Open()
        {
            view.Open(CollectionOpenFacts.OutOfRun(cards, []));
            view.ToggleSearch();
            return Render(view.AcceptCatalog(cards));
        }

        public string Refresh(string json)
        {
            SetCards(json);
            view.ResetCatalog();
            return Render(view.AcceptCatalog(cards));
        }

        private void SetCards(string json)
        {
            var snapshot = JsonSerializer.Deserialize<Catalog>(json, Json)
                ?? throw new JsonException("Missing catalog");
            var projected = snapshot.Cards.Select(Project).OfType<CollectionCardVm>().ToArray();
            if (projected.Length == 0)
                throw new JsonException("Missing eligible cards");
            cards = projected;
            identities = snapshot.Identities;
        }

        public string Close()
        {
            view.Close();
            return preference.Value;
        }

        public string Update(string action, string value)
        {
            CollectionRenderOutcome? outcome = action switch
            {
                "tab" => view.SetActiveTab(Facet<CollectionTabKind>(value)),
                "hero" => view.ToggleHero(Facet<CardHero>(value)),
                "allHeroes" => view.ToggleAllHeroes(),
                "source" => view.ToggleSource(value),
                "size" => view.ToggleSize(Facet<CardSize>(value)),
                "tier" => view.ToggleTier(Facet<CardTier>(value)),
                "tag" => view.ToggleTag(Facet<CardTag>(value)),
                "tagMode" => view.SetTagMatchMode(Facet<CollectionFacetMatchMode>(value)),
                "keyword" => Keyword(value),
                "keywordMode" => view.SetKeywordMatchMode(Facet<CollectionFacetMatchMode>(value)),
                "sort" => view.SetSortPriority(Facet<CollectionSortPriority>(value)),
                "reset" => view.ResetFilters(),
                "search" => Search(value),
                _ => throw new ArgumentOutOfRangeException(nameof(action)),
            };
            return Render(outcome ?? view.Rebuild());
        }

        private CollectionRenderOutcome? Search(string value)
        {
            view.SetSearchQuery(value);
            return view.TickSearch(0.17f, false);
        }

        private CollectionRenderOutcome? Keyword(string value)
        {
            var option = view.Rebuild().Model.AvailableKeywordOptions.First(option => option.ToString() == value);
            return view.ToggleKeyword(option);
        }

        private string Render(CollectionRenderOutcome outcome)
        {
            var model = outcome.Model;
            return JsonSerializer.Serialize(new
            {
                tab = model.ActiveTab.ToString(),
                hero = model.AllHeroesSelected ? "All" : (model.SelectedHero ?? CardHero.Common).ToString(),
                heroes = Names(model.AvailableHeroes),
                source = model.SelectedSourceKey,
                model.SourceSelectorEnabled,
                sources = model.AvailableSources.Select(source => new
                {
                    key = source.SourceKey,
                    name = identities.GetValueOrDefault(source.RepresentativeTemplateId)?.Name ?? source.DisplayName,
                }),
                query = model.SearchQuery,
                sizes = Names(model.AvailableSizes),
                selectedSizes = Names(model.SelectedSizes),
                tiers = Names(model.AvailableTiers),
                selectedTiers = Names(model.SelectedTiers),
                tags = Names(model.AvailableTags),
                selectedTags = Names(model.SelectedTags),
                tagMode = model.TagMatchMode.ToString(),
                keywords = Names(model.AvailableKeywordOptions),
                selectedKeywords = Names(model.SelectedKeywords).Concat(Names(model.SelectedMechanics)),
                keywordMode = model.KeywordMatchMode.ToString(),
                sort = model.SortPriority.ToString(),
                outcome.ResetScroll,
                outcome.ResetControlsScroll,
                ids = grid.Cards.Select(card => card.Id),
            }, Json);
        }

    }

    private static string[] MergeEffects(PreviewTier[] tiers) =>
        tiers.SelectMany(tier => tier.Effects.Keys).Distinct().OrderBy(int.Parse)
            .Select(id => CollectionTierTooltipTextMerger.Merge(tiers
                .Where(tier => tier.Effects.ContainsKey(id))
                .Select(tier => new CollectionTierTooltipText(Facet<CardTier>(tier.Tier), tier.Effects[id]))
                .ToArray(), keepValuesTogether: true)).Where(text => !string.IsNullOrWhiteSpace(text)).ToArray();

    private static string MergeStat(PreviewTier[] tiers, Func<PreviewTier, double?> stat) =>
        CollectionTierTooltipTextMerger.Merge(tiers
            .Select(tier => (tier.Tier, Value: stat(tier)))
            .Where(pair => pair.Value.HasValue)
            .Select(pair => new CollectionTierTooltipText(Facet<CardTier>(pair.Tier),
                pair.Value!.Value.ToString("0.##", CultureInfo.InvariantCulture))).ToArray());

    private static CollectionCardVm? Project(CardRow row)
    {
        if (CollectionCardEligibility.Classify(row.Type is "Item" or "Skill", row.Never,
                row.ArtKey, row.InternalName) != CollectionCardEligibilityReason.Accepted
            || !TryFacet(row.Size, out CardSize size) || !TryFacet(row.Tier, out CardTier tier))
            return null;

        var type = Facet<CardType>(row.Type);
        var tags = Facets<CardTag>(row.Tags);
        var hiddenTags = Facets<CardHiddenTag>(row.Hidden);
        var heroes = Facets<CardHero>(row.Heroes);
        var mechanics = Facets<CollectionMechanic>(row.Mechanics).Aggregate(CollectionMechanic.None,
            (all, next) => all | next);
        foreach (var tag in hiddenTags)
            if (CollectionMechanics.TryFromHiddenTag(tag, out var mechanic))
                mechanics |= mechanic;

        var enchantments = new Dictionary<CardEnchantment, CollectionCardEnchantmentFacets>();
        foreach (var (name, data) in row.Enchantments)
            if (TryFacet(name, out CardEnchantment enchantment))
                enchantments.Add(enchantment, new CollectionCardEnchantmentFacets(enchantment,
                    Facets<CardTag>(data.Tags), Facets<CardHiddenTag>(data.Hidden)));

        var corpus = CollectionCardSearch.BuildCorpus(new CollectionCardVm
        {
            DisplayName = string.Join(" ", new[] { row.Name, row.English }.Distinct()),
            Description = string.Join(" ", row.SearchDetails.Prepend(row.Description).Distinct()
                .Select(text => CollectionAbilityPlaceholders.DropAuraPlaceholders(
                    CollectionAbilityPlaceholders.Format(text, NoValue) ?? "")).Distinct()),
            InternalName = row.InternalName,
            Type = type, Size = size, StartingTier = tier, Tags = tags, Heroes = heroes,
            HiddenTags = hiddenTags, Mechanics = mechanics, ArtKey = row.ArtKey,
        });
        return new CollectionCardVm
        {
            Id = row.Id, Type = type, Size = size, StartingTier = tier, Heroes = heroes,
            Tags = tags, HiddenTags = hiddenTags, Mechanics = mechanics, DisplayName = row.Name,
            Description = row.Description, InternalName = row.InternalName, ArtKey = row.ArtKey,
            SearchText = corpus, IsEnchantable = enchantments.Count > 0, Enchantments = enchantments,
            IsPackage = hiddenTags.Contains(CardHiddenTag.Package),
        };
    }

    private static bool NoValue(string id, out string value, out string? unit)
    {
        value = "";
        unit = null;
        return false;
    }

    private static bool TryFacet<T>(string value, out T facet) where T : struct, Enum =>
        Enum.TryParse(value, out facet) && Enum.IsDefined(facet);

    private static T Facet<T>(string value) where T : struct, Enum => Enum.Parse<T>(value);

    private static T[] Facets<T>(IEnumerable<string> values) where T : struct, Enum =>
        values.Where(value => TryFacet<T>(value, out _)).Select(Facet<T>).Distinct().ToArray();

    private static IEnumerable<string> Names<T>(IEnumerable<T> values) =>
        values.Select(value => value!.ToString()!);

    private sealed class Grid : ICollectionGridPort
    {
        public IReadOnlyList<CollectionCardVm> Cards { get; private set; } = [];
        public CollectionGridProjection Current { get; private set; } = CollectionGridProjection.Empty;

        public CollectionGridProjection? Publish(IReadOnlyList<CollectionCardVm> cards, CollectionTabKind tab)
        {
            Cards = cards;
            Current = new(cards.Count, 0);
            return Current;
        }
    }

    private sealed class NoDayTier : ICollectionDayTierSource
    {
        public CollectionDayTiers Resolve() => default;
    }

    private sealed class Preference(string value) : ICollectionPanelHeroPreferenceStore
    {
        public string Value { get; private set; } = value;
        public CollectionPanelHeroPreferenceLoadResult Load(CollectionCatalogReadiness readiness,
            IReadOnlyCollection<CardHero> heroes) =>
            CollectionPanelHeroPreference.ResolveStored(Value.Length > 0, Value, readiness, heroes);
        public void Save(CardHero hero) => Value = CollectionPanelHeroPreference.Serialize(hero);
        public void Flush() { }
    }

    private sealed record Catalog(CardRow[] Cards, Dictionary<Guid, Identity> Identities);
    private sealed record Identity(string Name);
    private sealed record CardRow(Guid Id, string Name, string English, string InternalName, string ArtKey,
        string Type, string Size, string Tier, string[] Heroes, string[] Tags, string[] Hidden,
        string[] Mechanics, bool Never, string Description, string[] SearchDetails,
        Dictionary<string, Enchantment> Enchantments);
    private sealed record PreviewTier(string Tier, double? Cooldown, double? Ammo, Dictionary<string, string> Effects);
    private sealed record Enchantment(string[] Tags, string[] Hidden);
    private sealed record DetailInput(PreviewTier[] Preview, Dictionary<string, PreviewTier[]> Enchantments);
}
