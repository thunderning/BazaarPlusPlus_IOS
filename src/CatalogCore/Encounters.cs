using System.Runtime.InteropServices.JavaScript;
using System.Text.Json;
using BazaarPlusPlus.Core.Cards;
using BazaarPlusPlus.Core.GameState;
using BazaarPlusPlus.Game.EncounterPreview;
using Newtonsoft.Json.Linq;

namespace BazaarCatalog;

public static partial class Program
{
    private static EncounterCatalog? encounters;

    [JSExport]
    public static void LoadEncounters(string json) => encounters = new EncounterCatalog(JObject.Parse(json));

    [JSExport]
    public static string DescribeEncounters(string json)
    {
        var scene = JsonSerializer.Deserialize<EncounterScene>(json, Json)
            ?? throw new JsonException("Missing encounter scene");
        return JsonSerializer.Serialize(scene.Entries.Select(id => encounters?.Describe(id, scene)), Json);
    }

    private sealed record EncounterScene(Guid?[] Entries, int? Day, string? Hero, Guid? Mode);

    private sealed class EncounterCatalog
    {
        // GameData.db already uses the game enum names, as in the Android raw rows.
        private static readonly EncounterPreviewCardReader Reader = new((_, name) => name,
            name => TryFacet(name, out CardHero hero) ? hero : null);
        private static readonly EncounterChoicePlanParser Choices = new((_, name) => name);
        private static readonly EncounterRewardFilterParser Rewards = new((_, name) => name);
        private readonly Dictionary<Guid, JObject> cards;
        private readonly Dictionary<Guid, JToken> modes;
        private readonly JObject translations;

        public EncounterCatalog(JObject data)
        {
            cards = Index(data["cards"]);
            modes = Index(data["modes"]).ToDictionary(entry => entry.Key, entry =>
                entry.Value["ItemSkillSpawnTierPercantagesByDay"] ?? JValue.CreateNull());
            translations = data["translations"] as JObject ?? new JObject();
            EncounterPreviewLocalization.TextLocalizer = text => text.Key is { } key
                ? translations[key]?.Value<string>() : null;
        }

        public object? Describe(Guid? id, EncounterScene scene)
        {
            if (id is not { } templateId || !cards.TryGetValue(templateId, out var raw))
                return null;

            var template = Reader.ReadTemplate(raw)!;
            var warnings = new HashSet<string>();
            var description = Description(template, warnings);
            var dayTiers = DayTiers(scene);
            var rewards = new List<EncounterReward>();
            if (template.Kind is EncounterPreviewTemplateKind.Event or EncounterPreviewTemplateKind.EncounterStep)
            {
                CollectRewards(raw, template, scene.Day, dayTiers, null, warnings, rewards);
                if (Reader.ReadEvent(raw) is { } plan)
                {
                    var hero = scene.Hero is { } heroName && TryFacet(heroName, out CardHero facet) ? facet : (CardHero?)null;
                    foreach (var group in plan.ChoiceGroups)
                    {
                        if (group.DayCondition is { } day && scene.Day is { } currentDay && !day.Matches(currentDay))
                            continue;

                        foreach (var member in group.Members)
                        {
                            if (!cards.TryGetValue(member.TemplateId, out var step) ||
                                Reader.Classify(step["Type"]?.Value<string>()) != EncounterPreviewTemplateKind.EncounterStep)
                                continue;
                            var stepTemplate = Reader.ReadTemplate(step)!;
                            if (!EncounterHeroEligibility.Matches(stepTemplate.Heroes, hero))
                                continue;
                            var count = rewards.Count;
                            CollectRewards(step, stepTemplate, scene.Day, dayTiers,
                                EncounterPreviewLocalization.ResolveTitle(stepTemplate), warnings, rewards);
                            if (rewards.Count > count && (member.Requirements.Count > 0 ||
                                group.DayCondition is not null && scene.Day is null ||
                                hero is null && stepTemplate.Heroes.Any(value => value != CardHero.Common)))
                                warnings.Add("部分奖励的对局条件未确认");
                        }
                    }
                }
            }

            return new
            {
                title = EncounterPreviewLocalization.ResolveTitle(template) ?? template.InternalName,
                description,
                rewards,
                warnings,
            };
        }

        private void CollectRewards(JObject raw, EncounterPreviewTemplatePlan template, int? day,
            GameDataDayTierTable? dayTiers, string? source, HashSet<string> warnings, List<EncounterReward> rewards)
        {
            var contexts = raw.Descendants().OfType<JObject>()
                .Where(token => (string?)token["$type"] == "TActionGameDealCards")
                .Select(token => token["SpawnContext"]).OfType<JObject>().ToList();
            // The same spawn shape is used for shops. Only a free selection is a reward here.
            if (raw.SelectToken("SelectionContext.Rules.SelectionIsFree")?.Value<bool>() == true &&
                raw.SelectToken("SelectionContext.SpawnContext") is JObject freeSelection &&
                !HasTag(raw, "Merchant"))
                contexts.Add(freeSelection);

            foreach (var context in contexts)
            {
                if (context["Groups"] is not JArray groups)
                    continue;
                var groupPlans = Choices.TryParseEventChoiceGroups(context);
                var fixedCards = new List<string>();
                var hasUnknownConditions = false;
                var hasPool = false;
                foreach (var group in groups.OfType<JObject>())
                {
                    var prerequisites = group["Prerequisites"] as JArray;
                    if (prerequisites is { Count: > 0 })
                        hasUnknownConditions = true;
                    foreach (var filter in (group["Filters"] as JArray ?? []).OfType<JObject>())
                    {
                        if (filter["Constraints"] is JObject constraints)
                        {
                            var quantity = Choices.TryParseEventChoiceLimit(group) ?? Choices.TryParseEventChoiceLimit(context);
                            var reward = Rewards.ParsePool(context, group, filter, quantity);
                            if (reward?.CardType is CardType.Item or CardType.Skill)
                            {
                                rewards.Add(RandomReward(reward, source, template.Description.FallbackText, day, dayTiers));
                                hasPool = true;
                                if (constraints.DescendantsAndSelf().OfType<JObject>()
                                    .Any(value => (string?)value["$type"] == "ConstraintOr"))
                                    warnings.Add("部分奖励筛选条件未确认");
                            }
                            else if (constraints.DescendantsAndSelf().OfType<JObject>()
                                .Any(value => (string?)value["$type"] == "ConstraintCardType" &&
                                    (value["Types"] as JArray ?? []).Any(type => (string?)type is "Item" or "Skill")))
                            {
                                warnings.Add("奖励筛选条件未确认");
                            }
                        }
                    }
                }
                foreach (var id in groupPlans.SelectMany(group => group.Members).Select(member => member.TemplateId).Distinct())
                {
                    if (!cards.TryGetValue(id, out var rewardCard))
                    {
                        warnings.Add("部分奖励名称未确认");
                        continue;
                    }
                    var kind = Reader.Classify(rewardCard["Type"]?.Value<string>());
                    if (kind is EncounterPreviewTemplateKind.Item or EncounterPreviewTemplateKind.Skill)
                    {
                        var rewardTemplate = Reader.ReadTemplate(rewardCard)!;
                        fixedCards.Add(EncounterPreviewLocalization.ResolveTitle(rewardTemplate) ?? rewardTemplate.InternalName);
                    }
                }
                if (fixedCards.Count > 0)
                    rewards.Add(new(fixedCards.Count == 1 && !hasPool && !hasUnknownConditions
                        ? "指定奖励" : "指定候选", source, fixedCards.ToArray(), null, [], null, false));
                if (hasUnknownConditions && (fixedCards.Count > 0 || hasPool))
                    warnings.Add("部分奖励的对局条件未确认");
            }
        }

        private static EncounterReward RandomReward(EncounterRewardFilter filter, string? source, string? description,
            int? day, GameDataDayTierTable? dayTiers)
        {
            var facets = filter.Sizes.Select(value => value.ToString())
                .Concat(filter.Tags.Select(value => value.ToString()))
                .Concat(filter.Keywords.Select(value => value.ToString()))
                .Concat(filter.ExcludedTags.Select(value => "!" + value))
                .Concat(filter.ExcludedKeywords.Select(value => "!" + value))
                .Concat(filter.Tiers.Select(EncounterPreviewText.Tier)).ToArray();
            // Ask Core whether these odds apply. It suppresses them for explicit tiers and fixed pools.
            var quality = EncounterPreviewTextFormatter.BuildRewardQualityLine(filter, description, dayTiers);
            var distribution = quality.Length == 0 ? [] : dayTiers!.Entries.Select(entry =>
                new TierOdds(EncounterPreviewText.Tier(entry.Tier), entry.Percent)).ToArray();
            return new(filter.CardType == CardType.Skill ? "随机技能" : "随机物品", source, [], filter.Quantity,
                facets, distribution.Length > 0 ? new DayOdds(day!.Value, distribution) : null,
                dayTiers is null && filter.UsesDayTierDistribution);
        }

        private GameDataDayTierTable? DayTiers(EncounterScene scene)
        {
            if (scene.Day is not { } day || scene.Mode is not { } mode || !modes.TryGetValue(mode, out var tiers) ||
                tiers is not JObject byDay || byDay[day.ToString(System.Globalization.CultureInfo.InvariantCulture)] is not JObject weights)
                return null;
            return GameDataDayTierTable.FromWeights(Weight("Bronze"), Weight("Silver"), Weight("Gold"), Weight("Diamond"));

            float Weight(string name) => weights[name]?.Value<float>() ?? 0;
        }

        private static string? Description(EncounterPreviewTemplatePlan template, HashSet<string> warnings) =>
            EncounterPreviewLocalization.ResolveDescription(template,
                (Guid id, string effect, bool aura, out string value, out string? unit) =>
                {
                    warnings.Add("部分说明数值未确认");
                    value = "〔未确认〕";
                    unit = null;
                    return true;
                });

        private static Dictionary<Guid, JObject> Index(JToken? rows)
        {
            var result = new Dictionary<Guid, JObject>();
            foreach (var row in (rows as JArray ?? []).OfType<JObject>())
                if (Guid.TryParse((string?)row["Id"], out var id))
                    result[id] = row;
            return result;
        }

        private static bool HasTag(JObject card, string tag) =>
            (card["Tags"] as JArray ?? []).Any(value => (string?)value == tag);
    }

    private sealed record EncounterReward(string Kind, string? Source, string[] Names, int? Quantity,
        string[] Facets, DayOdds? Odds, bool UnconfirmedOdds);
    private sealed record DayOdds(int Day, TierOdds[] Tiers);
    private sealed record TierOdds(string Tier, double Percent);
}
