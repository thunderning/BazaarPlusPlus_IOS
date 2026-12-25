using System.Globalization;
using System.Runtime.InteropServices.JavaScript;
using System.Text.Json;
using BazaarPlusPlus.Core.Cards;
using BazaarPlusPlus.Core.GameState;
using BazaarPlusPlus.Game.CollectionPanel;
using BazaarPlusPlus.Game.EncounterPreview;
using Newtonsoft.Json.Linq;

namespace BazaarCatalog;

public static partial class Program
{
    private static EncounterCatalog? encounters;

    [JSExport]
    public static void LoadEncounters(string json) => encounters = new EncounterCatalog(JObject.Parse(json));

    [JSExport]
    public static void ClearEncounters() => encounters = null;

    [JSExport]
    public static string DescribeEncounterTooltip(string json)
    {
        var query = JsonSerializer.Deserialize(json, CatalogJsonContext.Default.EncounterQuery)
            ?? throw new JsonException("Missing encounter tooltip query");
        return encounters?.DescribeTooltip(query) ?? string.Empty;
    }

    [JSExport]
    public static string EncounterTooltipTemplates(string json)
    {
        var query = JsonSerializer.Deserialize(json, CatalogJsonContext.Default.EncounterQuery)
            ?? throw new JsonException("Missing encounter tooltip query");
        var ids = encounters?.NativeDescriptionsNeeded(query) ?? [];
        return JsonSerializer.Serialize(ids, CatalogJsonContext.Default.GuidArray);
    }

    private sealed class EncounterCatalog
    {
        // GameData.db already uses the game enum names, as in the Android raw rows.
        private static readonly EncounterPreviewCardReader Reader = new((_, name) => name, ParseTemplateHero);
        private static readonly EncounterChoicePlanParser Choices = new((_, name) => name);
        private static readonly EncounterRewardFilterParser Rewards = new((_, name) => name);
        private static readonly CardTier[] AllCardTiers = Enum.GetValues<CardTier>();
        private static readonly Dictionary<string, string> RewardFacetNames = new(StringComparer.Ordinal)
        {
            ["Weapon"] = "武器", ["Property"] = "地产", ["Food"] = "食物", ["Potion"] = "药剂",
            ["Tool"] = "工具", ["Vehicle"] = "载具", ["Aquatic"] = "水系", ["Friend"] = "伙伴",
            ["Core"] = "核心", ["Loot"] = "战利品", ["Ray"] = "射线", ["Dinosaur"] = "恐龙",
            ["Apparel"] = "服饰", ["Toy"] = "玩具", ["Tech"] = "科技", ["Dragon"] = "龙",
            ["Ingredient"] = "食材", ["Relic"] = "遗物", ["Reagent"] = "试剂", ["Map"] = "地图",
            ["Key"] = "钥匙", ["Drone"] = "无人机", ["Sigil"] = "符印", ["Trap"] = "陷阱",
            ["Instrument"] = "乐器", ["Damage"] = "伤害", ["Heal"] = "治疗", ["Burn"] = "灼烧",
            ["Poison"] = "剧毒", ["Freeze"] = "冰冻", ["Shield"] = "护盾", ["Health"] = "生命值",
            ["Slow"] = "减速", ["Haste"] = "加速", ["Cooldown"] = "冷却", ["Ammo"] = "弹药",
            ["Crit"] = "暴击", ["Charge"] = "充能", ["Regen"] = "生命再生", ["HealthRegen"] = "生命再生",
            ["Flying"] = "飞行", ["Multicast"] = "多重施放", ["Lifesteal"] = "吸血", ["Rage"] = "狂怒",
            ["Heated"] = "炽热", ["Chilled"] = "寒冷", ["Tempo"] = "节奏", ["Reload"] = "装填",
            ["Gold"] = "金币", ["Income"] = "收入", ["Experience"] = "经验值", ["Quest"] = "任务",
            ["Joy"] = "喜悦", ["Value"] = "价值", ["Economy"] = "经济", ["Package"] = "包裹",
            ["Strength"] = "力量", ["Toughness"] = "坚韧", ["Speed"] = "速度", ["Prestige"] = "声望",
        };
        // Some playable child templates still lack entries in the Simplified Chinese game cache.
        private static readonly Dictionary<string, string> MissingGameTranslations = new(StringComparer.Ordinal)
        {
            ["Pile of Gold 5"] = "一堆金币（5 枚）", ["Pile of Gold 6"] = "一堆金币（6 枚）",
            ["Escort the Convoy"] = "护送商队", ["Risky! Anything could happen here"] = "有风险，什么都可能发生！",
            ["An Ardous Journey"] = "艰难旅程", ["Dungeon chest"] = "地牢宝箱",
            ["Dungeon move forward 2"] = "继续深入地牢", ["Small Investment Payout"] = "小额投资回报",
            ["Wish for Wealth"] = "祈求财富", ["Wish for Immortality"] = "祈求长生", ["Wish for Fame"] = "祈求名望",
            ["Recover 3 Prestige"] = "恢复 3 点声望", ["Ifrit's Endowment"] = "伊弗利特的馈赠",
            ["Access the Vault"] = "进入金库", ["Reward"] = "奖励", ["Gain 100 Max Health"] = "提高 100 点生命上限",
            ["Get {ability.0} Feather (reduces Cooldown)"] = "获得 {ability.0} 根羽毛（缩短冷却）",
            ["Get {ability.0} Economic items or skills"] = "获得{ability.0}件经济物品或同等数量的技能",
        };
        public GameDataRunSkillTemplateProvider SkillTemplates { get; }
        private readonly Dictionary<Guid, JObject> cards;
        private readonly Dictionary<Guid, JToken> modes;
        private readonly Dictionary<int, LevelUpPreviewPlan> levels = new();
        private readonly Dictionary<string, string> translations;
        private readonly Dictionary<Guid, EncounterPreviewTemplatePlan?> templateCache = new();
        private readonly Dictionary<Guid, EncounterPreviewEventPlan?> eventCache = new();
        private readonly Dictionary<Guid, Guid?> packageMerchantCache = new();
        private readonly Dictionary<Guid, string[]> baseTagsCache = new();

        public EncounterCatalog(JObject data)
        {
            cards = Index(data["cards"]);
            modes = Index(data["modes"]).ToDictionary(entry => entry.Key, entry =>
                entry.Value["ItemSkillSpawnTierPercantagesByDay"] ?? JValue.CreateNull());
            translations = new Dictionary<string, string>(StringComparer.Ordinal);
            if (data["translations"] is JObject translationObj)
            {
                foreach (var prop in translationObj.Properties())
                {
                    if (prop.Value.Value<string>() is { } text)
                        translations[prop.Name] = text;
                }
            }
            SkillTemplates = new(cards, translations, Index(data["modes"]));
            foreach (var row in (data["levelUps"] as JArray ?? []).OfType<JObject>())
                if (row["Level"]?.Value<int>() is { } level && Choices.TryParseLevelUp(level, row, ParseHero) is { } plan)
                    levels[level] = plan;
        }

        private EncounterPreviewTemplatePlan? ReadTemplateCached(Guid id, JObject raw)
        {
            if (templateCache.TryGetValue(id, out var cached)) return cached;
            var parsed = Reader.ReadTemplate(raw);
            templateCache[id] = parsed;
            return parsed;
        }

        private EncounterPreviewEventPlan? ReadEventCached(Guid id, JObject raw)
        {
            if (eventCache.TryGetValue(id, out var cached)) return cached;
            var parsed = Reader.ReadEvent(raw);
            eventCache[id] = parsed;
            return parsed;
        }

        private Guid? ReadPackageMerchantCached(Guid id, JObject raw)
        {
            if (packageMerchantCache.TryGetValue(id, out var cached)) return cached;
            var parsed = Choices.TryParsePackageMerchant(raw);
            packageMerchantCache[id] = parsed;
            return parsed;
        }

        public Guid[] NativeDescriptionsNeeded(EncounterQuery query)
        {
            if (query.Level is { } level && levels.TryGetValue(level, out var rewards))
                return rewards.Groups.SelectMany(group => group.TemplateIds).Distinct().Where(id => HasDynamicDescription(id, true)).ToArray();
            if (!cards.TryGetValue(query.Id, out var raw))
                return [];
            if (ReadPackageMerchantCached(query.Id, raw) is { } merchant)
                return [merchant];
            if (Reader.Classify(raw.Value<string>("Type")) == EncounterPreviewTemplateKind.Event &&
                ReadEventCached(query.Id, raw) is { } plan)
                return RelatedTemplates(plan).Where(id => HasDynamicDescription(id, false)).ToArray();
            return [];
        }

        private bool HasDynamicDescription(Guid id, bool levelPreview)
        {
            if (!cards.TryGetValue(id, out var card) || ReadTemplateCached(id, card) is not { } template ||
                template.Kind == EncounterPreviewTemplateKind.CombatEncounter)
                return false;
            var description = AuthoredDescription(card, template, levelPreview);
            return description is not null && (description.Contains("{ability.", StringComparison.Ordinal) ||
                description.Contains("{aura.", StringComparison.Ordinal));
        }

        private static IEnumerable<Guid> RelatedTemplates(EncounterPreviewEventPlan plan) =>
            plan.ChoiceGroups.SelectMany(group => group.Members.Select(member => member.TemplateId))
                .Concat(plan.OutcomeGroups.SelectMany(group => group.Ids)).Append(plan.TemplateId).Distinct();

        private static CardHero? ParseTemplateHero(string? name) => TheDragonsHeroId.IsAlias(name)
            ? CardHero.TheDragons : name is not null && TryFacet(name, out CardHero facet) ? facet : null;

        private static CardHero? ParseHero(string? name) => ParseTemplateHero(name) is { } hero && hero != CardHero.Common
            ? hero : null;

        public string? DescribeTooltip(EncounterQuery query)
        {
            var hero = ParseHero(query.Hero);
            if (query.Level is { } level)
                return levels.TryGetValue(level, out var levelUp) ? LevelUpPreviewTextFormatter.Build(levelUp,
                    id => PresentTemplate(id, query), hero, currentLevel: level,
                    resolveLiveValue: ResolveFixedTemplateValue) : null;

            if (string.IsNullOrWhiteSpace(query.NativeText) || !cards.TryGetValue(query.Id, out var raw))
                return null;

            if (ReadPackageMerchantCached(query.Id, raw) is { } merchantId && PresentTemplate(merchantId, query) is { } target)
                return PackageMerchantSummaryText.Format(target.Title.FallbackText,
                    EncounterPreviewLocalization.ResolveDescription(target, ResolveFixedTemplateValue));

            var template = ReadTemplateCached(query.Id, raw)!;
            if (template.Kind is not (EncounterPreviewTemplateKind.Event or EncounterPreviewTemplateKind.EncounterStep))
                return null;

            var dayTiers = DayTiers(query);
            if (template.Kind == EncounterPreviewTemplateKind.EncounterStep && template.RewardFilter is { } filter)
                return EncounterPreviewTextFormatter.BuildRewardQualityLine(filter, query.NativeText, dayTiers);

            if (template.Kind == EncounterPreviewTemplateKind.Event && ReadEventCached(query.Id, raw) is { } plan)
            {
                if (plan.Merchant is { } merchant)
                    return DescribeMerchant(raw, template, query.NativeText, merchant, dayTiers);

                var templates = RelatedTemplates(plan).Select(id => PresentTemplate(id, query)).OfType<EncounterPreviewTemplatePlan>().ToArray();
                var inventory = query.Inventory is { } owned ? new EncounterInventory(owned.Select(card =>
                    new EncounterInventoryCard(card.Id, InventoryTags(card))).ToArray()) : null;
                var option = EncounterEventDetailResolver.TryResolve(plan,
                    new EncounterPreviewSnapshot([plan], templates), hero, inventory, query.Day, ResolveFixedTemplateValue);
                if (option is not null)
                {
                    var hasUnknownRequirements = inventory is null && (plan.ChoiceGroups.SelectMany(group => group.Members)
                        .Any(member => member.Requirements.Count > 0) || plan.OutcomeGroups.Any(group => group.Requirements.Count > 0));
                    if (hasUnknownRequirements && option.OutcomeGroups is { } outcomes)
                        option = new EncounterOption(option.TemplateId, option.DisplayName, option.ResultText, option.RewardFilter,
                            option.ChoiceDetails, outcomes.Select(group => new EncounterOutcomeView(null, group.IsEligible,
                                group.IsCombatPool, group.OptionCount, group.Details)).ToArray());
                    var preview = EncounterPreviewTextFormatter.Build(option, dayTiers: dayTiers);
                    if (!string.IsNullOrWhiteSpace(preview))
                        return hasUnknownRequirements ? preview + "\n部分奖励的对局条件未确认" : preview;
                }
            }

            var warnings = new HashSet<string>();
            var rewards = new List<EncounterReward>();
            CollectRewards(raw, template, dayTiers, warnings, rewards);
            return string.Join("\n", rewards.Select(reward =>
            {
                var detail = reward.Names.Length > 0 ? string.Join("、", reward.Names) : string.Join("、", reward.Facets);
                var odds = reward.Odds.Length > 0
                    ? "（" + string.Join("、", reward.Odds.Select(tier => FormattableString.Invariant($"{tier.Tier} {tier.Percent:0.##}%"))) + "）"
                    : reward.UnconfirmedOdds ? "（品阶概率未确认）" : "";
                return reward.Kind + (detail.Length > 0 ? "：" + detail : "") + odds;
            }).Concat(warnings).Distinct());
        }

        private string[] InventoryTags(EncounterOwnedCard owned)
        {
            static IEnumerable<string> Tags(JToken? entry, string name) =>
                entry?[name] is JArray tags ? tags.Values<string>().OfType<string>() : [];

            cards.TryGetValue(owned.Id, out var template);
            if (!baseTagsCache.TryGetValue(owned.Id, out var baseTags))
            {
                baseTags = template is null
                    ? []
                    : Tags(template, "Tags").Concat(Tags(template, "HiddenTags")).Distinct().ToArray();
                baseTagsCache[owned.Id] = baseTags;
            }
            var enchantment = owned.Enchantment is { } key ? (template?["Enchantments"] as JObject)?[key] : null;
            if (enchantment is null && (owned.Tags is null || owned.Tags.Length == 0))
                return baseTags;
            return (owned.Tags ?? []).Concat(baseTags)
                .Concat(Tags(enchantment, "Tags")).Concat(Tags(enchantment, "HiddenTags")).Distinct().ToArray();
        }

        private static string? DescribeMerchant(JObject raw, EncounterPreviewTemplatePlan template, string nativeText,
            EncounterMerchantTierRule rule, GameDataDayTierTable? dayTiers)
        {
            if (rule.FixedTier is { } pinned)
                return "固定品阶：" + EncounterPreviewTextFormatter.BuildQualityLine(null, pinned);

            // Fixed ID lists bypass the day's item sampling. A specific tier in the game's own
            // description can still identify the range even without a top-level tier behavior.
            var tiersInDescription = AllCardTiers.Where(tier =>
            {
                var (english, mainland, traditional) = EncounterPreviewText.TierForms(tier);
                return mainland.Length > 0 && (nativeText.Contains(mainland + "级", StringComparison.Ordinal) ||
                    nativeText.Contains(traditional + "級", StringComparison.Ordinal) ||
                    template.Description.FallbackText?.Contains(english + "-tier", StringComparison.OrdinalIgnoreCase) == true);
            }).ToArray();
            if (tiersInDescription is [var described])
                return "固定品阶：" + EncounterPreviewTextFormatter.BuildQualityLine(null, described);
            if (tiersInDescription.Length > 1 || !rule.UsesDayDistribution ||
                raw.SelectToken("SelectionContext.SpawnContext.Groups") is not JArray groups)
                return null;

            var filters = groups.OfType<JObject>().SelectMany(group => group["Filters"] as JArray ?? []).ToArray();
            if (filters.Length == 0 || filters.Any(filter => (string?)filter["$type"] != "TSpawnFilterQuery"))
                return null;

            var quality = EncounterPreviewTextFormatter.BuildQualityLine(dayTiers, null);
            return quality.Length == 0 ? "当日品阶概率未确认" : "当日品阶：" + quality;
        }

        private void CollectRewards(JObject raw, EncounterPreviewTemplatePlan template,
            GameDataDayTierTable? dayTiers, HashSet<string> warnings, List<EncounterReward> rewards)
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
                                var behaviors = (context["Behaviors"] as JArray ?? [])
                                    .Concat(group["Behaviors"] as JArray ?? []).OfType<JObject>().ToArray();
                                var hasHeroConstraint = constraints.DescendantsAndSelf().OfType<JObject>()
                                    .Any(value => (string?)value["$type"] == "ConstraintHero");
                                rewards.Add(RandomReward(reward, template.Description.FallbackText, dayTiers,
                                    mixedTypes, behaviors, hasHeroConstraint));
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
                        var rewardTemplate = ReadTemplateCached(id, rewardCard)!;
                        fixedCards.Add(Localize(rewardTemplate.Title) ?? rewardTemplate.InternalName);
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
                    rewards.Add(new(fixedReward ? "指定奖励" : "指定候选", fixedCards.ToArray(), [], [], false));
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

        private static EncounterReward RandomReward(EncounterRewardFilter filter, string? description,
            GameDataDayTierTable? dayTiers, bool mixedTypes,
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
            var facets = filter.Sizes.Select(CollectionPanelText.Size)
                .Concat(filter.Tags.Select(value => RewardFacet(value.ToString())))
                .Concat(filter.Keywords.Select(value => RewardFacet(value.ToString())))
                .Concat(filter.ExcludedTags.Select(value => RewardFacet(value.ToString(), excluded: true)))
                .Concat(filter.ExcludedKeywords.Select(value => RewardFacet(value.ToString(), excluded: true)))
                .Concat(tiers.Select(EncounterPreviewText.Tier))
                .Concat(anyHero ? ["来自任意英雄"] : Array.Empty<string>()).Distinct().ToArray();
            // Ask Core whether these odds apply. It suppresses them for explicit tiers and fixed pools.
            var quality = fixedTier is null ? EncounterPreviewTextFormatter.BuildRewardQualityLine(filter, description, dayTiers) : "";
            var distribution = quality.Length == 0 ? [] : dayTiers!.Entries.Select(entry =>
                new TierOdds(EncounterPreviewText.Tier(entry.Tier), entry.Percent)).ToArray();
            var kind = mixedTypes ? "随机物品或技能" : filter.CardType == CardType.Skill ? "随机技能" : "随机物品";
            return new(kind, [], facets, distribution,
                fixedTier is null && dayTiers is null && filter.UsesDayTierDistribution);
        }

        private static string RewardFacet(string name, bool excluded = false)
        {
            const string referenceSuffix = "Reference";
            var isReference = name.EndsWith(referenceSuffix, StringComparison.Ordinal);
            var key = isReference ? name[..^referenceSuffix.Length] : name;
            if (!RewardFacetNames.TryGetValue(key, out var text))
                return excluded ? "排除条件未确认" : "筛选条件未确认";
            return (excluded ? "排除" : "") + (isReference ? "提及" : "") + text;
        }

        private EncounterPreviewTemplatePlan? PresentTemplate(Guid id, EncounterQuery query)
        {
            if (!cards.TryGetValue(id, out var raw) || ReadTemplateCached(id, raw) is not { } template)
                return null;
            var authored = AuthoredDescription(raw, template, query.Level.HasValue);
            var description = ClarifyOffer(raw, authored);
            if (description == authored && query.NativeDescriptions?.GetValueOrDefault(id) is { Length: > 0 } native &&
                !native.Contains("{ability.", StringComparison.Ordinal) && !native.Contains("{aura.", StringComparison.Ordinal))
                description = ClarifyOffer(raw, native);
            return new(template.TemplateId, template.Kind, template.Heroes, template.InternalName,
                new(null, Localize(template.Title)), new(null, description), template.AbilityValues, template.RewardFilter);
        }

        private string? AuthoredDescription(JObject raw, EncounterPreviewTemplatePlan template, bool levelPreview)
        {
            var description = Localize(template.Description);
            if (!string.IsNullOrWhiteSpace(description) ||
                (!levelPreview && template.Kind is not (EncounterPreviewTemplateKind.Event or EncounterPreviewTemplateKind.EncounterStep)))
                return description;
            var tooltips = raw.SelectToken("Localization.Tooltips") as JArray ?? [];
            var lines = tooltips.OfType<JObject>().Select(tooltip => tooltip["Content"] as JObject)
                .OfType<JObject>().Select(content => Localize(new EncounterPreviewLocalizedText(
                    content.Value<string>("Key"), content.Value<string>("Text"))))
                .Where(line => !string.IsNullOrWhiteSpace(line)).Distinct().ToArray();
            return lines.Length == 0 ? null : string.Join("\n", lines);
        }

        private static string? ClarifyOffer(JObject raw, string? description)
        {
            if (description is null || raw["Abilities"] is not JObject abilities)
                return description;
            foreach (var ability in abilities.Properties())
            {
                var action = ability.Value["Action"] as JObject;
                if ((string?)action?["$type"] != "TActionGameDealCards" ||
                    action.SelectToken("SelectionContextRules.CanSelectMultiple")?.Value<bool>() != false ||
                    Choices.TryParseEventChoiceLimit(action["SpawnContext"]) is not int count || count <= 1)
                    continue;
                var placeholder = "{ability." + ability.Name + "}";
                foreach (var number in new[] { placeholder, count.ToString(CultureInfo.InvariantCulture) })
                {
                    if (description.StartsWith("获得" + number, StringComparison.Ordinal))
                        return "提供" + description["获得".Length..] + "（可选 1 个）";
                    if (description.StartsWith("Get " + number, StringComparison.OrdinalIgnoreCase))
                        return "Offer " + description["Get ".Length..] + " (choose one)";
                }
            }
            return description;
        }

        private string? Localize(EncounterPreviewLocalizedText text)
        {
            if (text.Key is { } key && translations.TryGetValue(key, out var translated) && !string.IsNullOrWhiteSpace(translated))
                return translated;
            if (text.FallbackText is { Length: > 0 } fallback)
                return MissingGameTranslations.GetValueOrDefault(fallback, fallback);
            return text.Key;
        }

        private GameDataDayTierTable? DayTiers(EncounterQuery scene)
        {
            if (scene.Day is not { } day || scene.Mode is not { } mode || !modes.TryGetValue(mode, out var tiers) ||
                tiers is not JObject byDay || byDay[day.ToString(CultureInfo.InvariantCulture)] is not JObject weights)
                return null;
            return GameDataDayTierTable.FromWeights(Weight("Bronze"), Weight("Silver"), Weight("Gold"), Weight("Diamond"));

            float Weight(string name) => weights[name]?.Value<float>() ?? 0;
        }

        private bool ResolveFixedTemplateValue(Guid id, string effect, bool aura, out string value, out string? unit)
        {
            unit = null;
            cards.TryGetValue(id, out var raw);
            var action = (raw?[aura ? "Auras" : "Abilities"] as JObject)?[effect]?["Action"] as JObject;
            if ((string?)action?["$type"] is "TActionGameSpawnCards" or "TActionGameDealCards" &&
                action.SelectToken("SpawnContext.Limit") is JObject limit &&
                (string?)limit["$type"] == "TFixedValue" &&
                limit["Value"] is JValue quantity && quantity.Type is JTokenType.Float or JTokenType.Integer)
            {
                var count = quantity.Value<double>();
                if (count >= 0 && count <= int.MaxValue && count == Math.Truncate(count))
                {
                    value = ((int)count).ToString(CultureInfo.InvariantCulture);
                    return true;
                }
            }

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
            value = "〔未确认〕";
            return true;
        }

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
    private sealed record EncounterReward(string Kind, string[] Names, string[] Facets, TierOdds[] Odds, bool UnconfirmedOdds);
    private sealed record TierOdds(string Tier, double Percent);
}
