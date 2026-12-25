using System.Text.Json.Serialization;
using BazaarPlusPlus.Game.LiveBuildPanel.Recommendations;

namespace BazaarCatalog;

[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase,
    PropertyNameCaseInsensitive = true,
    NumberHandling = JsonNumberHandling.AllowReadingFromString)]
[JsonSerializable(typeof(RunSkillResult))]
[JsonSerializable(typeof(CatalogInput))]
[JsonSerializable(typeof(CatalogModelOutput))]
[JsonSerializable(typeof(DetailInput))]
[JsonSerializable(typeof(DetailOutput))]
[JsonSerializable(typeof(PedestalInput))]
[JsonSerializable(typeof(ItemPreviewSceneOutput))]
[JsonSerializable(typeof(Dictionary<string, AttributeValues>))]
[JsonSerializable(typeof(Dictionary<string, int>))]
[JsonSerializable(typeof(InlineUpgradeDiff[]))]
[JsonSerializable(typeof(EncounterQuery))]
[JsonSerializable(typeof(Guid[]))]
[JsonSerializable(typeof(TenWinInput))]
[JsonSerializable(typeof(Dictionary<Guid, string>))]
[JsonSerializable(typeof(TenWinCorpusOutput))]
[JsonSerializable(typeof(TenWinMatchOutput[]))]
[JsonSerializable(typeof(TenWinViewOutput))]
internal partial class CatalogJsonContext : JsonSerializerContext;

internal sealed record CatalogInput(CatalogCardRow[] Cards, Dictionary<Guid, CatalogIdentity> Identities);
internal sealed record CatalogIdentity(string Name);
internal sealed record CatalogCardRow(Guid Id, string Name, string English, string InternalName, string ArtKey,
    string Type, string Size, string Tier, string[] Heroes, string[] Tags, string[] Hidden,
    string[] Mechanics, bool Never, string Description, string[] SearchDetails,
    Dictionary<string, CatalogEnchantment> Enchantments);
internal sealed record CatalogPreviewTier(string Tier, double? Cooldown, double? Ammo, Dictionary<string, string> Effects);
internal sealed record CatalogEnchantment(string[] Tags, string[] Hidden);
internal sealed record DetailInput(CatalogPreviewTier[] Preview, Dictionary<string, CatalogPreviewTier[]> Enchantments);

internal sealed record CatalogSourceOutput(string Key, string Name);
internal sealed record CatalogModelOutput(
    string Tab,
    string Hero,
    string[] Heroes,
    string Source,
    bool SourceSelectorEnabled,
    CatalogSourceOutput[] Sources,
    string Query,
    string[] Sizes,
    string[] SelectedSizes,
    string[] Tiers,
    string[] SelectedTiers,
    string[] Tags,
    string[] SelectedTags,
    string TagMode,
    string[] Keywords,
    string[] SelectedKeywords,
    string KeywordMode,
    string Sort,
    bool ResetScroll,
    bool ResetControlsScroll,
    Guid[] Ids);

internal sealed record DetailStatsOutput(string[] Effects, string Cooldown, string Ammo);
internal sealed record DetailEnchantmentOutput(string Name, string Color, string[] Effects);
internal sealed record DetailOutput(
    string[] Effects,
    string Cooldown,
    string Ammo,
    DetailStatsOutput Starting,
    bool HasHigherTier,
    DetailEnchantmentOutput[] Enchantments);

internal sealed record PedestalInput(Guid? Current, Guid[] Offers);
internal sealed record AttributeValues(int? Current, int? Base, int? Next,
    float? CurrentMultiplier, float? NextMultiplier);
internal sealed record ItemPreviewSceneOutput(
    bool UpgradeDefault,
    bool EnchantDefault,
    string[] Enchantments,
    Dictionary<string, string> Colors);
internal sealed record InlineUpgradeDiff(string Original, string Preview);

internal sealed record EncounterOwnedCard(Guid Id, string[] Tags, string? Enchantment);
internal sealed record EncounterQuery(Guid Id, string NativeText, int? Day, string? Hero, Guid? Mode,
    int? Level, EncounterOwnedCard[]? Inventory, Dictionary<Guid, string>? NativeDescriptions);

internal sealed record TenWinCard(Guid Id);
internal sealed record TenWinInput(string? Hero, TenWinCard[] Board, TenWinCard[] Stash, TenWinCard[] Shop);
internal sealed record TenWinCorpusOutput(DateTimeOffset GeneratedAtUtc, DateTimeOffset WindowEndUtc, int BuildCount);
internal sealed record TenWinMatchOutput(int Id, int Hits, int LiveStateScore);
internal sealed record TenWinViewOutput(TenWinStats Stats, TenWinLayoutItem[] Cards);
