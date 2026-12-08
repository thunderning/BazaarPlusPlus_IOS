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
    public static void SyncSearch(string value) => Session.SyncSearch(value);

    [JSExport]
    public static string Update(string action, string value) => Session.Update(action, value);

    [JSExport]
    public static string Refresh(string json) => Session.Refresh(json);

    [JSExport]
    public static string Reopen() => Session.Reopen();

    [JSExport]
    public static string Detail(string json)
    {
        var card = JsonSerializer.Deserialize(json, CatalogJsonContext.Default.DetailInput)
            ?? throw new JsonException("Missing card details");
        var starting = card.Preview.Length > 0 ? new[] { card.Preview[0] } : [];
        var enchantments = card.Enchantments
            .OrderBy(entry => TryFacet(entry.Key, out CardEnchantment type) ? (int)type : int.MaxValue)
            .Select(entry => new DetailEnchantmentOutput(
                entry.Key,
                "#" + ItemEnchantPreviewText.ColorHex(entry.Key),
                MergeEffects(entry.Value)))
            .Where(entry => entry.Effects.Length > 0)
            .ToArray();
        var details = new DetailOutput(
            MergeEffects(card.Preview),
            MergeStat(card.Preview, tier => tier.Cooldown is > 0 ? tier.Cooldown / 1000 : null),
            MergeStat(card.Preview, tier => tier.Ammo is > 0 ? tier.Ammo : null),
            new DetailStatsOutput(
                MergeEffects(starting),
                MergeStat(starting, tier => tier.Cooldown is > 0 ? tier.Cooldown / 1000 : null),
                MergeStat(starting, tier => tier.Ammo is > 0 ? tier.Ammo : null)),
            card.Preview.Length > 1,
            enchantments);
        return JsonSerializer.Serialize(details, CatalogJsonContext.Default.DetailOutput);
    }

    [JSExport]
    public static string Close() => Session.Close();

    [JSExport]
    public static void ClearCatalog() => session = null;

    private static CatalogSession Session =>
        session ?? throw new InvalidOperationException("Catalog has not been opened.");

    private sealed class CatalogSession
    {
        private static readonly EmbeddedCollectionSourceCatalog SharedSourceCatalog =
            new(CollectionPanelHeroPreference.IsSupportedHero);
        private static readonly NoDayTier SharedNoDayTier = new();

        private IReadOnlyList<CollectionCardVm> cards = [];
        private readonly Grid grid = new();
        private readonly Preference preference;
        private CollectionViewState view;
        private Dictionary<Guid, CatalogIdentity> identities = new();
        private IReadOnlyList<CollectionKeywordFacetOption> lastKeywordOptions = [];
        private bool pendingSearchSync;

        public CatalogSession(string json, string savedHero)
        {
            SetCards(json);
            preference = new Preference(savedHero);
            view = CreateView();
        }

        private CollectionViewState CreateView() => new(grid, SharedSourceCatalog, SharedNoDayTier, preference);

        public string Reopen()
        {
            pendingSearchSync = false;
            view = CreateView();
            return Open();
        }

        public string Open()
        {
            pendingSearchSync = false;
            view.Open(CollectionOpenFacts.OutOfRun(cards, []));
            view.ToggleSearch();
            return Render(view.AcceptCatalog(cards));
        }

        public string Refresh(string json)
        {
            pendingSearchSync = false;
            SetCards(json);
            view.ResetCatalog();
            return Render(view.AcceptCatalog(cards));
        }

        public void SyncSearch(string value)
        {
            view.SetSearchQuery(value);
            pendingSearchSync = true;
        }

        private void SetCards(string json)
        {
            var snapshot = JsonSerializer.Deserialize(json, CatalogJsonContext.Default.CatalogInput)
                ?? throw new JsonException("Missing catalog");
            var projected = new List<CollectionCardVm>(snapshot.Cards.Length);
            foreach (var row in snapshot.Cards)
            {
                if (Project(row) is { } card)
                    projected.Add(card);
            }
            if (projected.Count == 0)
                throw new JsonException("Missing eligible cards");
            cards = projected.ToArray();
            identities = snapshot.Identities;
        }

        public string Close()
        {
            pendingSearchSync = false;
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
            if (action is "search" or "reset")
                pendingSearchSync = false;
            else if (pendingSearchSync)
            {
                pendingSearchSync = false;
                outcome ??= view.TickSearch(0.17f, false);
            }
            return Render(outcome ?? view.Rebuild());
        }

        private CollectionRenderOutcome? Search(string value)
        {
            view.SetSearchQuery(value);
            return view.TickSearch(0.17f, false);
        }

        private CollectionRenderOutcome? Keyword(string value)
        {
            var options = lastKeywordOptions.Count > 0
                ? lastKeywordOptions
                : view.Rebuild().Model.AvailableKeywordOptions;
            CollectionKeywordFacetOption? found = null;
            foreach (var option in options)
            {
                if (option.ToString() == value)
                {
                    found = option;
                    break;
                }
            }
            found ??= view.Rebuild().Model.AvailableKeywordOptions.First(option => option.ToString() == value);
            return view.ToggleKeyword(found.Value);
        }

        private string Render(CollectionRenderOutcome outcome)
        {
            var model = outcome.Model;
            lastKeywordOptions = model.AvailableKeywordOptions;
            var sources = new CatalogSourceOutput[model.AvailableSources.Count];
            for (var i = 0; i < model.AvailableSources.Count; i++)
            {
                var source = model.AvailableSources[i];
                sources[i] = new CatalogSourceOutput(
                    source.SourceKey,
                    identities.GetValueOrDefault(source.RepresentativeTemplateId)?.Name ?? source.DisplayName);
            }
            var selectedKeywords = new string[model.SelectedKeywords.Count + model.SelectedMechanics.Count];
            var keywordIndex = 0;
            foreach (var keyword in model.SelectedKeywords)
                selectedKeywords[keywordIndex++] = EnumName(keyword);
            foreach (var mechanic in model.SelectedMechanics)
                selectedKeywords[keywordIndex++] = EnumName(mechanic);
            var ids = new Guid[grid.Cards.Count];
            for (var i = 0; i < grid.Cards.Count; i++)
                ids[i] = grid.Cards[i].Id;

            var output = new CatalogModelOutput(
                EnumName(model.ActiveTab),
                model.AllHeroesSelected ? "All" : EnumName(model.SelectedHero ?? CardHero.Common),
                Names(model.AvailableHeroes),
                model.SelectedSourceKey ?? string.Empty,
                model.SourceSelectorEnabled,
                sources,
                model.SearchQuery,
                Names(model.AvailableSizes),
                Names(model.SelectedSizes),
                Names(model.AvailableTiers),
                Names(model.SelectedTiers),
                Names(model.AvailableTags),
                Names(model.SelectedTags),
                EnumName(model.TagMatchMode),
                Names(model.AvailableKeywordOptions),
                selectedKeywords,
                EnumName(model.KeywordMatchMode),
                EnumName(model.SortPriority),
                outcome.ResetScroll,
                outcome.ResetControlsScroll,
                ids);
            return JsonSerializer.Serialize(output, CatalogJsonContext.Default.CatalogModelOutput);
        }
    }

    private static string[] MergeEffects(CatalogPreviewTier[] tiers)
    {
        if (tiers.Length == 0) return [];
        var effectIds = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var tier in tiers)
        {
            foreach (var key in tier.Effects.Keys)
            {
                if (seen.Add(key)) effectIds.Add(key);
            }
        }
        if (effectIds.Count == 0) return [];
        effectIds.Sort((left, right) => int.Parse(left).CompareTo(int.Parse(right)));
        var merged = new List<string>(effectIds.Count);
        var buffer = new List<CollectionTierTooltipText>(tiers.Length);
        foreach (var id in effectIds)
        {
            buffer.Clear();
            foreach (var tier in tiers)
            {
                if (tier.Effects.TryGetValue(id, out var text))
                    buffer.Add(new CollectionTierTooltipText(Facet<CardTier>(tier.Tier), text));
            }
            var line = CollectionTierTooltipTextMerger.Merge(buffer, keepValuesTogether: true);
            if (!string.IsNullOrWhiteSpace(line)) merged.Add(line);
        }
        return merged.ToArray();
    }

    private static string MergeStat(CatalogPreviewTier[] tiers, Func<CatalogPreviewTier, double?> stat)
    {
        if (tiers.Length == 0) return string.Empty;
        var entries = new List<CollectionTierTooltipText>(tiers.Length);
        foreach (var tier in tiers)
        {
            if (stat(tier) is { } value)
                entries.Add(new CollectionTierTooltipText(Facet<CardTier>(tier.Tier),
                    value.ToString("0.##", CultureInfo.InvariantCulture)));
        }
        return CollectionTierTooltipTextMerger.Merge(entries);
    }

    private static CollectionCardVm? Project(CatalogCardRow row)
    {
        if (CollectionCardEligibility.Classify(row.Type is "Item" or "Skill", row.Never,
                row.ArtKey, row.InternalName) != CollectionCardEligibilityReason.Accepted
            || !TryFacet(row.Size, out CardSize size) || !TryFacet(row.Tier, out CardTier tier))
            return null;

        var type = Facet<CardType>(row.Type);
        var tags = Facets<CardTag>(row.Tags);
        var hiddenTags = Facets<CardHiddenTag>(row.Hidden);
        var heroes = Facets<CardHero>(row.Heroes);
        var mechanics = CollectionMechanic.None;
        foreach (var mechanic in Facets<CollectionMechanic>(row.Mechanics))
            mechanics |= mechanic;
        foreach (var tag in hiddenTags)
            if (CollectionMechanics.TryFromHiddenTag(tag, out var mechanic))
                mechanics |= mechanic;

        var enchantments = new Dictionary<CardEnchantment, CollectionCardEnchantmentFacets>();
        foreach (var (name, data) in row.Enchantments)
            if (TryFacet(name, out CardEnchantment enchantment))
                enchantments.Add(enchantment, new CollectionCardEnchantmentFacets(enchantment,
                    Facets<CardTag>(data.Tags), Facets<CardHiddenTag>(data.Hidden)));

        var displayName = string.Equals(row.Name, row.English, StringComparison.Ordinal) || string.IsNullOrEmpty(row.English)
            ? row.Name
            : string.IsNullOrEmpty(row.Name) ? row.English : row.Name + " " + row.English;
        var detailLines = new List<string>(1 + row.SearchDetails.Length);
        var seenDetail = new HashSet<string>(StringComparer.Ordinal);
        void AddDetail(string rawText)
        {
            var formatted = CollectionAbilityPlaceholders.DropAuraPlaceholders(
                CollectionAbilityPlaceholders.Format(rawText, NoValue) ?? "");
            if (seenDetail.Add(formatted))
                detailLines.Add(formatted);
        }
        AddDetail(row.Description);
        foreach (var rawText in row.SearchDetails)
            AddDetail(rawText);

        var corpus = CollectionCardSearch.BuildCorpus(new CollectionCardVm
        {
            DisplayName = displayName,
            Description = string.Join(" ", detailLines),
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

    private static class EnumLookup<T> where T : struct, Enum
    {
        public static readonly Dictionary<string, T> ByName;
        public static readonly Dictionary<T, string> Names;

        static EnumLookup()
        {
            var names = Enum.GetNames<T>();
            var values = Enum.GetValues<T>();
            ByName = new Dictionary<string, T>(names.Length, StringComparer.Ordinal);
            Names = new Dictionary<T, string>(values.Length);
            for (var i = 0; i < names.Length; i++)
            {
                ByName[names[i]] = values[i];
                Names.TryAdd(values[i], names[i]);
            }
        }
    }

    private static bool TryFacet<T>(string value, out T facet) where T : struct, Enum
    {
        if (EnumLookup<T>.ByName.TryGetValue(value, out facet))
            return true;
        return Enum.TryParse(value, out facet) && Enum.IsDefined(facet);
    }

    private static T Facet<T>(string value) where T : struct, Enum =>
        EnumLookup<T>.ByName.TryGetValue(value, out var facet) ? facet : Enum.Parse<T>(value);

    private static T[] Facets<T>(string[] values) where T : struct, Enum
    {
        if (values.Length == 0) return [];
        var list = new List<T>(values.Length);
        var seen = new HashSet<T>();
        foreach (var value in values)
        {
            if (TryFacet(value, out T facet) && seen.Add(facet))
                list.Add(facet);
        }
        return list.Count == 0 ? [] : list.ToArray();
    }

    private static string EnumName<T>(T value) where T : struct, Enum =>
        EnumLookup<T>.Names.TryGetValue(value, out var name) ? name : value.ToString();

    private static string[] Names<T>(IReadOnlyCollection<T> values) where T : struct, Enum
    {
        if (values.Count == 0) return [];
        var result = new string[values.Count];
        var i = 0;
        foreach (var value in values)
            result[i++] = EnumName(value);
        return result;
    }

    private static string[] Names(IReadOnlyList<CollectionKeywordFacetOption> values)
    {
        if (values.Count == 0) return [];
        var result = new string[values.Count];
        for (var i = 0; i < values.Count; i++)
            result[i] = values[i].ToString();
        return result;
    }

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
}
