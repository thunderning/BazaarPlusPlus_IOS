using System.Runtime.InteropServices.JavaScript;
using System.Globalization;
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
            var description = Description(raw, template, warnings);
            var dayTiers = DayTiers(scene);
            var rewards = new List<EncounterReward>();
            if (template.Kind is EncounterPreviewTemplateKind.Event or EncounterPreviewTemplateKind.EncounterStep)
            {
                CollectRewards(raw, template, scene.Day, dayTiers, null, warnings, rewards);
                if (Reader.ReadEvent(raw) is { } plan)
                {
                    var hero = scene.Hero is { } heroName && TryFacet(heroName, out CardHero facet) ? facet : (CardHero?)null;
                    var groups = plan.ChoiceGroups.Select(group => (
                        group.DayCondition, group.IsRandomPool, group.Members))
                        .Concat(plan.OutcomeGroups.Select(group => (
                            group.DayCondition, true, (IReadOnlyList<EncounterStepReference>)group.Ids
                                .Select(id => new EncounterStepReference(id, group.Requirements)).ToArray())));
                    foreach (var (condition, random, members) in groups)
                    {
                        if (condition is { } day && scene.Day is { } currentDay && !day.Matches(currentDay))
                            continue;

                        foreach (var member in members)
                        {
                            if (!cards.TryGetValue(member.TemplateId, out var step) ||
                                Reader.Classify(step["Type"]?.Value<string>()) != EncounterPreviewTemplateKind.EncounterStep)
                                continue;
                            var stepTemplate = Reader.ReadTemplate(step)!;
                            if (!EncounterHeroEligibility.Matches(stepTemplate.Heroes, hero))
                                continue;
                            var count = rewards.Count;
                            var stepTitle = EncounterPreviewLocalization.ResolveTitle(stepTemplate) ?? stepTemplate.InternalName;
                            CollectRewards(step, stepTemplate, scene.Day, dayTiers,
                                random ? $"可能结果 · {stepTitle}" : stepTitle, warnings, rewards);
                            if (rewards.Count > count && (member.Requirements.Count > 0 ||
                                condition is not null && scene.Day is null ||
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
                .Where(token => token["SpawnContext"] is JObject)
                .Select(token => new RewardContext((JObject)token["SpawnContext"]!,
                    token.SelectToken("SelectionContextRules.CanSelectMultiple")?.Value<bool>() != true,
                    token.Ancestors().OfType<JObject>().Any(HasPrerequisites))).ToList();
            // The same spawn shape is used for shops. Only a free selection is a reward here.
            if (raw.SelectToken("SelectionContext.Rules.SelectionIsFree")?.Value<bool>() == true &&
                raw.SelectToken("SelectionContext.SpawnContext") is JObject freeSelection &&
                !HasTag(raw, "Merchant"))
                contexts.Add(new(freeSelection,
                    raw.SelectToken("SelectionContext.Rules.CanSelectMultiple")?.Value<bool>() != true, false));

            foreach (var (context, singlePick, gatedAction) in contexts)
            {
                if (context["Groups"] is not JArray groups)
                    continue;
                var groupPlans = Choices.TryParseEventChoiceGroups(context);
                var fixedCards = new List<string>();
                var hasUnknownConditions = gatedAction;
                var hasPool = false;
                var otherFilters = false;
                var offerCount = Choices.TryParseEventChoiceLimit(context);
                foreach (var group in groups.OfType<JObject>())
                {
                    hasUnknownConditions |= HasPrerequisites(group);
                    foreach (var filter in (group["Filters"] as JArray ?? []).OfType<JObject>())
                    {
                        hasUnknownConditions |= HasPrerequisites(filter);
                        otherFilters |= (string?)filter["$type"] is not ("TSpawnFilterIdList" or "TSpawnFilterQuery");
                        if (filter["Constraints"] is JObject constraints)
                        {
                            hasPool = true;
                            var safeFilter = (JObject)filter.DeepClone();
                            if (RemoveAlternatives(safeFilter))
                                warnings.Add("部分奖励筛选条件未确认");
                            var reward = Rewards.ParsePool(context, group, safeFilter, null);
                            if (reward?.CardType is CardType.Item or CardType.Skill)
                            {
                                var mixedTypes = (safeFilter["Constraints"] as JObject)?.DescendantsAndSelf()
                                    .OfType<JObject>().Any(value => (string?)value["$type"] == "ConstraintCardType" &&
                                        (value["Types"] as JArray ?? []).Any(type => (string?)type == "Item") &&
                                        (value["Types"] as JArray ?? []).Any(type => (string?)type == "Skill")) == true;
                                var count = groups.Count == 1
                                    ? Choices.TryParseEventChoiceLimit(group) ?? offerCount : null;
                                var behaviors = (context["Behaviors"] as JArray ?? [])
                                    .Concat(group["Behaviors"] as JArray ?? []).OfType<JObject>().ToArray();
                                var hasHeroConstraint = constraints.DescendantsAndSelf().OfType<JObject>()
                                    .Any(value => (string?)value["$type"] == "ConstraintHero");
                                rewards.Add(RandomReward(reward, source, template.Description.FallbackText, day, dayTiers,
                                    count, singlePick, mixedTypes, behaviors, hasHeroConstraint));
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
                var referenced = groupPlans.SelectMany(group => group.Members).Select(member => member.TemplateId)
                    .Distinct().ToArray();
                foreach (var id in referenced)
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
                {
                    var allAssigned = fixedCards.Count == referenced.Length && !hasPool && !otherFilters && !hasUnknownConditions;
                    var fixedReward = allAssigned && (fixedCards.Count == 1 ||
                        !singlePick && offerCount >= fixedCards.Count &&
                        (string?)context["SelectionMethod"] == "Sequential" &&
                        groups.OfType<JObject>().All(group => (string?)group["SelectionMethod"] == "Sequential" &&
                            Choices.TryParseEventChoiceLimit(group) is null));
                    rewards.Add(new(fixedReward ? "指定奖励" : "指定候选", source, fixedCards.ToArray(),
                        null, false, [], null, false));
                }
                if (hasUnknownConditions && (fixedCards.Count > 0 || hasPool))
                    warnings.Add("部分奖励的对局条件未确认");
            }
        }

        private static bool HasPrerequisites(JObject token) =>
            token["Prerequisites"] is JContainer { HasValues: true };

        private static bool RemoveAlternatives(JObject filter)
        {
            var alternatives = filter.Descendants().OfType<JObject>()
                .Where(value => (string?)value["$type"] == "ConstraintOr").ToArray();
            foreach (var alternative in alternatives)
                if (alternative.Parent is JProperty property)
                    property.Value = new JObject();
                else
                    alternative.Replace(new JObject());
            return alternatives.Length > 0;
        }

        private static EncounterReward RandomReward(EncounterRewardFilter filter, string? source, string? description,
            int? day, GameDataDayTierTable? dayTiers, int? offerCount, bool singlePick, bool mixedTypes,
            IReadOnlyList<JObject> behaviors, bool hasHeroConstraint)
        {
            // A positive singleton spawn tier narrows the pool even when its query allows other tiers.
            var pins = behaviors.Where(behavior => (string?)behavior["$type"] == "TSpawnBehaviorTier" &&
                    (bool?)behavior["IsNot"] != true && behavior["Tiers"] is JArray { Count: 1 })
                .Select(behavior => (string?)behavior["Tiers"]![0]).Distinct().ToArray();
            var fixedTier = pins is [string pin] && TryFacet(pin, out CardTier tier) && filter.Tiers.Contains(tier)
                ? tier : (CardTier?)null;
            var tiers = fixedTier is { } fixedValue ? new[] { fixedValue } : filter.Tiers;
            var anyHero = !hasHeroConstraint && behaviors.Any(behavior => (string?)behavior["$type"] == "TSpawnBehaviorIgnoreHero" &&
                (bool?)behavior["IgnoreHero"] == true);
            var facets = filter.Sizes.Select(value => value.ToString())
                .Concat(filter.Tags.Select(value => value.ToString()))
                .Concat(filter.Keywords.Select(value => value.ToString()))
                .Concat(filter.ExcludedTags.Select(value => "!" + value))
                .Concat(filter.ExcludedKeywords.Select(value => "!" + value))
                .Concat(tiers.Select(EncounterPreviewText.Tier))
                .Concat(anyHero ? ["来自任意英雄"] : Array.Empty<string>()).ToArray();
            // Ask Core whether these odds apply. It suppresses them for explicit tiers and fixed pools.
            var quality = fixedTier is null ? EncounterPreviewTextFormatter.BuildRewardQualityLine(filter, description, dayTiers) : "";
            var distribution = quality.Length == 0 ? [] : dayTiers!.Entries.Select(entry =>
                new TierOdds(EncounterPreviewText.Tier(entry.Tier), entry.Percent)).ToArray();
            var kind = mixedTypes ? "随机物品或技能" : filter.CardType == CardType.Skill ? "随机技能" : "随机物品";
            return new(kind, source, [], offerCount,
                singlePick, facets, distribution.Length > 0 ? new DayOdds(day!.Value, distribution) : null,
                fixedTier is null && dayTiers is null && filter.UsesDayTierDistribution);
        }

        private GameDataDayTierTable? DayTiers(EncounterScene scene)
        {
            if (scene.Day is not { } day || scene.Mode is not { } mode || !modes.TryGetValue(mode, out var tiers) ||
                tiers is not JObject byDay || byDay[day.ToString(CultureInfo.InvariantCulture)] is not JObject weights)
                return null;
            return GameDataDayTierTable.FromWeights(Weight("Bronze"), Weight("Silver"), Weight("Gold"), Weight("Diamond"));

            float Weight(string name) => weights[name]?.Value<float>() ?? 0;
        }

        private static string? Description(JObject raw, EncounterPreviewTemplatePlan template, HashSet<string> warnings) =>
            EncounterPreviewLocalization.ResolveDescription(template,
                (Guid id, string effect, bool aura, out string value, out string? unit) =>
                {
                    unit = null;
                    var action = (raw[aura ? "Auras" : "Abilities"] as JObject)?[effect]?["Action"] as JObject;
                    var fixedValue = (action?["Value"] ?? action?["ReferenceValue"]) as JObject;
                    if ((string?)fixedValue?["$type"] == "TFixedValue" && fixedValue?["Value"] is JValue number &&
                        number.Type is JTokenType.Float or JTokenType.Integer)
                    {
                        var amount = number.Value<double>();
                        if ((string?)action?["AttributeType"] is "CooldownMax" or "FreezeAmount" or "HasteAmount" or "SlowAmount" or "ChargeAmount")
                            amount /= 1000;
                        value = amount.ToString("0.##", CultureInfo.InvariantCulture);
                        return true;
                    }
                    warnings.Add("部分说明数值未确认");
                    value = "〔未确认〕";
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

    private sealed record RewardContext(JObject Context, bool SinglePick, bool GatedAction);
    private sealed record EncounterReward(string Kind, string? Source, string[] Names, int? OfferCount,
        bool SinglePick, string[] Facets, DayOdds? Odds, bool UnconfirmedOdds);
    private sealed record DayOdds(int Day, TierOdds[] Tiers);
    private sealed record TierOdds(string Tier, double Percent);
}
