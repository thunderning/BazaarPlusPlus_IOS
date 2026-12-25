using System.Runtime.InteropServices.JavaScript;
using BazaarPlusPlus.Core.Cards;
using BazaarPlusPlus.Game.RunSkillImpact;
using BazaarPlusPlus.Localization;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using ActionSpec = BazaarPlusPlus.Game.RunSkillImpact.RunSkillAbilityActionSpec;
using Aura = BazaarPlusPlus.Game.RunSkillImpact.RunSkillAuraActionSpec;
using Condition = BazaarPlusPlus.Game.RunSkillImpact.RunSkillCardCondition;
using Trigger = BazaarPlusPlus.Game.RunSkillImpact.RunSkillTriggerSpec;
using ValueSpec = BazaarPlusPlus.Game.RunSkillImpact.RunSkillValueSpec;
using Owner = BazaarPlusPlus.Game.RunSkillImpact.RunSkillCardOwner;
using Section = BazaarPlusPlus.Game.RunSkillImpact.RunSkillCardSection;
using static BazaarCatalog.GameDataRunSkillTemplateProvider;

namespace BazaarCatalog;

internal sealed class GameDataRunSkillTemplateProvider(
    Dictionary<Guid, JObject> cards, Dictionary<string, string> translations,
    Dictionary<Guid, JObject> modes) : IRunSkillTemplateProvider
{
    private sealed record Projection(RunCardCatalogInfo Info, RunSkillTemplate? Skill,
        Dictionary<(string Action, string Id), string> Writers);
    private readonly Dictionary<Guid, Projection> cache = new();
    internal Guid? Mode { get; set; }
    public RunSkillTemplate? GetSkillTemplate(Guid id) => Lookup(id)?.Skill;
    public RunCardCatalogInfo? GetCardInfo(Guid id) => Lookup(id)?.Info;
    public int? GetStandardItemBuyPrice(CardSize size, CardTier tier) =>
        Mode is Guid mode ? modes.GetValueOrDefault(mode)?.SelectToken($"StandardPrices.ItemBuyPrices.{size}.{tier}")?.Value<int?>() : null;
    internal string? Writer(Guid id, string action, string effect) =>
        Lookup(id)?.Writers.GetValueOrDefault((action, effect));
    internal string? Title(Guid id) =>
        cards.GetValueOrDefault(id)?.SelectToken("Localization.Title.Key")?.Value<string>() is { } key
            ? translations.GetValueOrDefault(key) : null;

    internal static string? Text(JToken? o, string k) => (o as JObject)?[k]?.Value<string>();
    internal static T Parse<T>(string? s, T fallback = default) where T : struct, Enum =>
        Enum.TryParse<T>(s, out var v) && Enum.IsDefined(v) ? v : fallback;
    internal static IEnumerable<JObject> Rows(JToken? o) => (o as JArray)?.OfType<JObject>() ?? [];
    internal static string[] ReadStrings(JToken? o) => (o as JArray)?.Values<string>().OfType<string>().ToArray() ?? [];
    internal static T[] ReadFacets<T>(JToken? o) where T : struct, Enum =>
        ReadStrings(o).SelectMany(s => Enum.TryParse<T>(s, out var v) && Enum.IsDefined(v) ? new[] { v } : []).ToArray();
    internal static Dictionary<string, int> ReadAttributes(JToken? o) =>
        (o as JObject)?.Properties().Where(p => p.Value.Type == JTokenType.Integer)
            .ToDictionary(p => p.Name, p => (int)p.Value) ?? new();
    internal static RunRerollRules? Rerolls(JToken? o) => o is JObject
        ? new((int?)o["TotalAllowedRerolls"], (int?)o["CostIncrease"], (int?)o["StartingCost"], (int?)o["CostMax"]) : null;
    private static string? Kind(JToken? o) => Text(o, "$type");
    private static bool Flag(JToken? o, string k) => (bool?)(o as JObject)?[k] == true;
    private static RunSkillSectionScope Scope(JToken? o) => Text(o, "TargetSection") switch
    {
        "AbsolutePlayerHand" or "SelfHand" => RunSkillSectionScope.SelfHand,
        "AbsolutePlayerStash" or "SelfStash" => RunSkillSectionScope.SelfStash,
        "AbsolutePlayerHandAndStash" or "SelfHandAndStash" => RunSkillSectionScope.SelfHandAndStash,
        "AbsolutePlayerSkills" or "SelfSkills" => RunSkillSectionScope.SelfSkills,
        "SelfBoard" => RunSkillSectionScope.SelfBoard,
        "SelectionSet" => RunSkillSectionScope.SelectionSet,
        _ => RunSkillSectionScope.Other
    };
    private static bool Player(JToken? o) => (Kind(o), Text(o, "TargetMode")) is
        ("TTargetPlayerRelative", "Self") or ("TTargetPlayerAbsolute", "Player") or
        ("TTargetPlayer", "Self" or "AbsolutePlayer" or "Both");

    private static Condition? Match(JToken? node)
    {
        if (node is not JObject o) return null;
        bool neg = Flag(o, "IsNot");
        var op = Parse<RunSkillListOperator>(Text(o, "Operator"));
        Condition[] Children() => Rows(o["Constraints"] ?? o["Conditions"]).Select(Match).OfType<Condition>().ToArray();
        return Kind(o) switch
        {
            "TCardConditionalAnd" or "ConstraintAnd" => new Condition.And(Children()),
            "TCardConditionalOr" or "ConstraintOr" => new Condition.Or(Children()),
            "TCardConditionalType" => new Condition.CardType([Parse<CardType>(Text(o, "CardType"))], neg),
            "ConstraintCardType" => new Condition.CardType(ReadFacets<CardType>(o["Types"]), neg),
            "ConstraintTag" => new Condition.Tag(ReadFacets<CardTag>(o["Tags"]), neg ? RunSkillListOperator.None : RunSkillListOperator.Any),
            "TCardConditionalTag" => new Condition.Tag(ReadFacets<CardTag>(o["Tags"]), op),
            "ConstraintHiddenTag" => new Condition.HiddenTag(ReadStrings(o["HiddenTags"]), IsNot: neg),
            "TCardConditionalHiddenTag" => new Condition.HiddenTag(ReadStrings(o["Tags"]), op),
            "TCardConditionalHero" or "ConstraintHero" => new Condition.Hero(ReadFacets<CardHero>(o["Heroes"]), op, neg),
            "TCardConditionalSize" or "ConstraintSize" => new Condition.Size(ReadFacets<CardSize>(o["Sizes"]), neg),
            "TCardConditionalTier" or "ConstraintTier" => new Condition.Tier(ReadFacets<CardTier>(o["Tiers"]), neg),
            "TCardConditionalId" when Guid.TryParse(Text(o, "Id"), out var id) => new Condition.TemplateId([id], neg),
            "TSpawnFilterIdList" or "ConstraintId" => new Condition.TemplateId(
                ReadStrings(o["Ids"]).Where(s => Guid.TryParse(s, out _)).Select(Guid.Parse).ToArray(), neg),
            "TSpawnFilterQuery" => Match(o["Constraints"]) ?? new Condition.Any(),
            "TSpawnFilterTarget" => Match(o.SelectToken("Target.Conditions")) ?? new Condition.Unsupported(),
            _ => new Condition.Unsupported()
        };
    }

    private static ValueSpec? Optional(JToken? o) => o is JObject ? Value(o) : null;
    private static ValueSpec Value(JToken? o)
    {
        if (o is not JObject v) return new ValueSpec.Unsupported();
        if (Kind(v) == "TFixedValue") return new ValueSpec.Fixed((double?)v["Value"] ?? 0);
        if (Kind(v) == "TReferenceValueAttributeChange") return new ValueSpec.AttributeChange();
        RunSkillValueModifier? modifier = null;
        if (v["Modifier"] is JObject m)
        {
            if (Kind(m["Value"]) != "TFixedValue" ||
                !Enum.TryParse<RunSkillValueModifierMode>(Text(m, "ModifyMode"), out var mode))
                return new ValueSpec.Unsupported();
            modifier = new(mode, (double?)m.SelectToken("Value.Value") ?? 0, Flag(m, "ShouldRound"));
        }
        var target = v["Target"] as JObject;
        return Kind(v) switch
        {
            "TReferenceValueCardCount" when Kind(target) == "TTargetCardSection" =>
                new ValueSpec.SectionCardCount(Scope(target), Match(target?["Conditions"]), modifier),
            "TReferenceValueCardAttribute" or "TReferenceValueCardAttributeUnscaled" when Kind(target) == "TTargetCardSelf" =>
                new ValueSpec.SelfCardAttribute(Text(v, "AttributeType")!, modifier),
            _ => new ValueSpec.Unsupported()
        };
    }

    private static RunDayPrerequisite? Day(JObject o)
    {
        foreach (var p in Rows(o["Prerequisites"]))
            if (Kind(p) == "TPrerequisiteRun" && p["Conditions"] is JObject d &&
                Kind(d) == "TRunConditionalCurrentDay" &&
                Enum.TryParse<RunSkillComparisonOp>(Text(d, "ComparisonOperator"), out var op))
                return new(op, (int?)d["CurrentDay"] ?? 0);
        return null;
    }

    private static RunSkillSpawnGroupSpec Group(JObject o)
    {
        var filters = Rows(o["Filters"]).Select(Match).OfType<Condition>().ToArray();
        return new(filters.Length switch { 0 => new Condition.Any(), 1 => filters[0], _ => new Condition.And(filters) },
            Optional(o["Limit"]), Day(o));
    }

    private static Trigger ReadTrigger(JToken? node)
    {
        if (node is not JObject t) return new Trigger.Other();
        var s = t["Subject"] as JObject;
        bool self = Kind(s) == "TTargetCardSelf";
        bool exclude = Flag(s, "ExcludeSelf");
        var combat = Text(t, "CombatType");
        return Kind(t) switch
        {
            "TTriggerOr" => new Trigger.Or(Rows(t["Triggers"]).Select(ReadTrigger).ToArray()),
            "TTriggerOnCardPurchased" => new Trigger.CardPurchased(Match(s?["Conditions"]), self, exclude),
            "TTriggerOnCardSold" => new Trigger.CardSold(Match(s?["Conditions"]), exclude),
            "TTriggerOnCardSelected" => new Trigger.CardSelected(),
            "TTriggerOnCardUpgraded" => new Trigger.CardUpgraded(self, Flag(t, "ExcludeFusion")),
            "TTriggerOnDayStarted" => new Trigger.DayStarted(),
            "TTriggerOnHourStarted" => new Trigger.HourStarted(),
            "TTriggerOnEncounterSelected" => new Trigger.EncounterSelected(Match(t["Conditions"])),
            "TTriggerOnEncounterCardsDealt" => new Trigger.EncounterCardsDealt(Match(t["Conditions"])),
            "TTriggerOnFightStarted" => new Trigger.FightStarted(combat),
            "TTriggerOnFightEnded" => new Trigger.FightEnded(combat, Text(t, "CombatOutcome") is "Lose" ? "Loss" : Text(t, "CombatOutcome")),
            "TTriggerOnPlayerAttributeChanged" => new Trigger.PlayerAttributeChanged(Text(t, "AttributeType")!, Text(t, "ChangeType"), Player(s)),
            "TTriggerOnCardQuestCompleted" => new Trigger.CardQuestCompleted(Scope(s) == RunSkillSectionScope.SelfHandAndStash),
            _ => new Trigger.Other()
        };
    }

    private static RunSkillAbilitySpec Ability(string id, JObject o, List<ActionSpec> actions)
    {
        RunTriggerSourceTierPrerequisite? tier = null;
        RunSkillCardCountPrerequisite? count = null;
        foreach (var p in Rows(o["Prerequisites"]))
        {
            if (Kind(p) != "TPrerequisiteCardCount" || p["Subject"] is not JObject s) continue;
            if (Kind(s) == "TTargetCardTriggerSource" && s["Conditions"] is JObject c && Kind(c) == "TCardConditionalTier")
                tier = new(ReadFacets<CardTier>(c["Tiers"]), Flag(c, "IsNot"));
            else if (Kind(s) == "TTargetCardSection" && Enum.TryParse<RunSkillComparisonOp>(Text(p, "Comparison"), out var op))
                count = new(Scope(s), Match(s["Conditions"]), op, (int?)p["Amount"] ?? 0);
        }
        return new(Text(o, "Id") ?? id, Parse<RunSkillEffectWorksIn>(Text(o, "WorksIn")),
            ReadTrigger(o["Trigger"]), actions, Day(o), tier, count);
    }

    private static IEnumerable<JObject> Actions(JObject action) => Kind(action) == "TActionAnd"
        ? Rows(action["Actions"]).SelectMany(Actions) : [action];

    private static RunSkillAttributeOp Operation(JObject a) => Parse(Text(a, "Operation"), RunSkillAttributeOp.Other);
    private static Aura ReadAura(JObject a, string? attribute) => (Kind(a), attribute) switch
    {
        ("TAuraActionPlayerModifyAttribute", "Income") => new Aura.IncomeAura(Value(a["Value"]), Player(a["Target"])),
        ("TAuraActionPlayerModifyAttribute", "RerollCostModifier") => new Aura.RerollCostAura(Value(a["Value"]), Player(a["Target"])),
        ("TAuraActionCardModifyAttribute", "BuyPrice") => new Aura.BuyPriceAura(Operation(a), Value(a["Value"]), Match(a.SelectToken("Target.Conditions"))),
        ("TAuraActionCardModifyAttribute", "SellPrice") => new Aura.SellPriceAura(Operation(a), Value(a["Value"]), Match(a.SelectToken("Target.Conditions"))),
        _ => new Aura.Other()
    };

    private Projection? Lookup(Guid id)
    {
        if (cache.TryGetValue(id, out var result)) return result;
        if (!cards.TryGetValue(id, out var card)) return null;
        var type = Parse<CardType>(Text(card, "Type"));
        var skill = type == CardType.Skill;
        var tiers = new Dictionary<CardTier, RunSkillTierData>();
        var prices = new Dictionary<CardTier, int>();
        var abilities = new Dictionary<string, RunSkillAbilitySpec>();
        var auras = new Dictionary<string, RunSkillAuraSpec>();
        var writers = new Dictionary<(string, string), string>();
        foreach (var (key, row) in card["Tiers"] as JObject ?? new())
        {
            if (row is not JObject t || !Enum.TryParse<CardTier>(key, out var tier)) continue;
            var attributes = ReadAttributes(t["Attributes"]);
            tiers[tier] = new(ReadStrings(t["AbilityIds"]), ReadStrings(t["AuraIds"]), attributes);
            if (type == CardType.Item && attributes.TryGetValue("BuyPrice", out var price)) prices[tier] = price;
        }
        foreach (var (key, row) in card["Abilities"] as JObject ?? new())
        {
            if (row is not JObject o || o["Action"] is not JObject root) continue;
            var actions = new List<ActionSpec>();
            var attributes = new HashSet<(string Action, string Attribute)>();
            foreach (var a in Actions(root))
            {
                var attr = Text(a, "AttributeType");
                bool permanent = skill && a["Duration"] is null or { Type: JTokenType.Null };
                switch (Kind(a))
                {
                    case "TActionPlayerModifyAttribute" when attr != null:
                        attributes.Add(("PlayerModifyAttribute", attr));
                        if (permanent) actions.Add(new ActionSpec.PermanentPlayerAttributeModify(attr, Operation(a), Value(a["Value"]), Player(a["Target"])));
                        break;
                    case "TActionCardModifyAttribute" when attr != null:
                        attributes.Add(("CardModifyAttribute", attr));
                        if (permanent && attr == "BuyPrice") actions.Add(new ActionSpec.CardBuyPriceModify(Operation(a), Value(a["Value"])));
                        break;
                    case "TActionGameSpawnCards" when a["SpawnContext"] is JObject q && Kind(q) == "TSpawnContextQuery":
                        actions.Add(new ActionSpec.SpawnCards(new(Rows(q["Groups"]).Select(Group).ToArray(),
                            Text(q, "SelectionMethod") ?? "", Optional(q["Limit"])), Player(a["TargetPlayer"])));
                        break;
                    case "TActionCardUpgrade" when skill:
                        actions.Add(new ActionSpec.CardUpgrade(Optional(a["TargetCount"])));
                        break;
                }
            }
            foreach (var group in attributes.GroupBy(x => x.Action))
                if (group.Count() == 1) writers[(group.Key, key)] = group.First().Attribute;
            if (skill || (actions.Count > 0 && (type != CardType.Item || card["Tiers"] is not JObject ||
                tiers.Values.Any(t => t.AbilityIds.Contains(key))))) abilities[key] = Ability(key, o, actions);
        }
        foreach (var (key, row) in card["Auras"] as JObject ?? new())
        {
            if (row is not JObject o || o["Action"] is not JObject a) continue;
            var attr = Text(a, "AttributeType");
            if (attr != null && Kind(a) is "TAuraActionPlayerModifyAttribute" or "TAuraActionCardModifyAttribute")
                writers[("Aura", key)] = attr;
            if (skill) auras[key] = new(Text(o, "Id") ?? key, Parse<RunSkillEffectWorksIn>(Text(o, "WorksIn")), ReadAura(a, attr));
        }
        var start = Parse<CardTier>(Text(card, "StartingTier"));
        var info = new RunCardCatalogInfo(id, type, Parse<CardSize>(Text(card, "Size")), start,
            ReadFacets<CardTag>(card["Tags"]), ReadStrings(card["HiddenTags"]), ReadFacets<CardHero>(card["Heroes"]),
            prices.Count > 0 ? prices : null, !skill && abilities.Count > 0 ? abilities.Values.ToArray() : null,
            Rerolls(card.SelectToken("SelectionContext.Rules.RerollRules")),
            card.SelectToken("Localization.Title.Text")?.Value<string>() ?? Text(card, "InternalName"));
        return cache[id] = new(info, skill ? new(id, start, tiers, abilities, auras) : null, writers);
    }
}

internal sealed record RunSkillResult(string StateJson, Dictionary<string, string> Lines);

public static partial class Program
{
    private static SkillSession? skills;

    [JSExport]
    public static string BeginRunSkillImpact(string stateJson)
    {
        var session = new SkillSession();
        if (!string.IsNullOrWhiteSpace(stateJson))
        {
            try { session.Restore(JObject.Parse(stateJson)); }
            catch (JsonException) { session = new(); }
        }
        skills = session;
        return session.Result();
    }

    [JSExport]
    public static string ObserveRunSkillImpact(string json) =>
        (skills ?? throw new InvalidOperationException("No active run")).Observe(JObject.Parse(json));

    [JSExport]
    public static void EndRunSkillImpact() => skills = null;

    private sealed class SkillSession
    {
        private GameDataRunSkillTemplateProvider Provider => encounters?.SkillTemplates ??
            throw new InvalidOperationException("Catalog unavailable");
        private RunSkillImpactPersistedState state = new();
        private bool? combat;
        private Guid? mode;

        public void Restore(JObject data)
        {
            state = data.ToObject<RunSkillImpactPersistedState>() ?? new();
            combat = (bool?)data["EnteredPve"];
            mode = (Guid?)data["Mode"];
        }

        public string Result()
        {
            var lines = new Dictionary<string, string>();
            foreach (var (id, card) in state.Cards)
                if (card is { Type: CardType.Skill, IsEquipped: true, Owner: Owner.Player, Section: not Section.SelectionSet }
                    && state.Ledger.TryGetValue(id, out var entries)
                    && RunSkillImpactFormatter.Format(new(entries), "zh-CN", BppChineseLocaleMode.Mainland, Provider.Title) is { Length: > 0 } line)
                    lines[id] = line;
            var data = JObject.FromObject(state);
            data["EnteredPve"] = combat;
            data["Mode"] = mode;
            return System.Text.Json.JsonSerializer.Serialize(new RunSkillResult(data.ToString(Formatting.None), lines),
                CatalogJsonContext.Default.RunSkillResult);
        }

        private static string Id(JToken o, string key = "InstanceId") => Text(o, key) ?? "";
        private static T? Maybe<T>(JToken o, string key) where T : struct, Enum =>
            Enum.TryParse<T>(Text(o, key), out var v) ? v : null;
        private static bool? Combat(string? name) => name switch { "Combat" => true, "PVPCombat" => false, _ => null };

        public string Observe(JObject input)
        {
            var kind = Text(input, "Kind");
            var id = Text(input, "MessageId");
            var key = $"{kind}:{id}";
            if (!string.IsNullOrEmpty(id) && state.MessageIds.Contains(key)) return Result();
            mode = (Guid?)input["GameModeId"] ?? mode;
            Provider.Mode = mode;
            var tracker = new RunSkillImpactTracker(Provider, state);
            var cards = Rows(input["Cards"]).Where(c => Id(c).Length > 0).ToArray();
            var events = Rows(input["Events"]).ToArray();
            // The dispatch happens before Data.Entities changes. Resolve even forward references.
            var index = new Dictionary<string, Guid>();
            foreach (var c in cards.Concat(events))
                if (Guid.TryParse(Text(c, "TemplateId"), out var template)) index[Id(c)] = template;
            Guid? Resolve(string? instance) => string.IsNullOrEmpty(instance) ? null :
                index.TryGetValue(instance, out var t) ? t : state.Cards.GetValueOrDefault(instance)?.TemplateId ??
                (Guid.TryParse(instance, out var guid) ? guid : null);
            string? Writer(JObject e, string action) => Resolve(Text(e, "Source")) is Guid source
                ? Provider.Writer(source, action, Id(e, "EffectId")) : null;
            RunSkillEffectExecutedEvent Effect(JObject e) => new(Id(e, "EffectId"), Id(e, "ActionType"),
                Text(e, "Source"), Text(e, "TriggerSource"), (bool?)e["TargetIsPlayer"] == true,
                Text(e, "TargetCard"), Writer(e, Id(e, "ActionType")));
            static RunSkillEffectTarget[] Targets(JToken? a) =>
                Rows(a).Select(t => new RunSkillEffectTarget(Text(t, "InstanceId"))).ToArray();
            RunSkillEffectAuraExecutedEvent AuraEvent(JObject e) => new(Id(e, "EffectId"), Text(e, "Source"),
                Targets(e["AppliedTo"]), Targets(e["RemovedFrom"]), Writer(e, "Aura"));

            RunSkillGameSimEvent? Project(JObject e)
            {
                var instance = Id(e);
                var owner = Parse<Owner>(Text(e, "Owner"));
                var section = Parse<Section>(Text(e, "Section"));
                var type = Parse<CardType>(Text(e, "Type"));
                return Text(e, "Kind") switch
                {
                    "CardSpawned" when index.TryGetValue(instance, out var spawn) => new RunSkillCardSpawnedEvent(instance, spawn, type, owner, section),
                    "CardDealt" when index.TryGetValue(instance, out var deal) => new RunSkillCardDealtEvent(instance, deal, type),
                    "CardPurchased" => new RunSkillCardPurchasedEvent(instance, (int)e["BuyPrice"]!, owner, section),
                    "CardSold" => new RunSkillCardSoldEvent(instance, (int)e["SellPrice"]!),
                    "CardFused" => new RunSkillCardFusedEvent(Id(e, "SelectedInstanceId"), Id(e, "FusedInstanceId"), Parse<CardTier>(Text(e, "NewTier"))),
                    "CardUpgraded" => new RunSkillCardUpgradedEvent(instance, Parse<CardTier>(Text(e, "NewTier"))),
                    "CardMoved" => new RunSkillCardMovedEvent(instance, owner, section),
                    "CardDisposed" => new RunSkillCardDisposedEvent(instance),
                    "PlayerSkillEquipped" => new RunSkillPlayerSkillEquippedEvent(instance, owner),
                    "EffectExecuted" => Effect(e),
                    "EffectAuraExecuted" => AuraEvent(e),
                    "PlayerIncomeGained" => new RunSkillPlayerIncomeGainedEvent((int)e["Amount"]!),
                    "RunDayChanged" => new RunSkillRunDayChangedEvent((int)e["NewDay"]!),
                    "RunHourChanged" => new RunSkillRunHourChangedEvent((int)e["NewHour"]!),
                    "RunRerollCostChanged" => new RunSkillRerollCostChangedEvent((int)e["NewCost"]!),
                    "StateTransitioned" => new RunSkillStateTransitionedEvent(Id(e, "ToState"), Resolve(Text(e, "CurrentEncounterId"))),
                    _ => null
                };
            }

            var selection = ReadStrings(input["SelectionSet"]).ToHashSet();
            var transition = events.LastOrDefault(e => Text(e, "Kind") == "StateTransitioned");
            var encounter = Resolve(Text(input, "CurrentEncounterId")) ?? Resolve(Text(transition, "CurrentEncounterId"));
            var next = Text(input, "StateName") ?? Text(transition, "ToState");
            var tier = encounter is Guid templateId
                ? cards.Where(c => Resolve(Id(c)) == templateId).Select(c => Maybe<CardTier>(c, "Tier")).FirstOrDefault(t => t != null)
                    ?? (state.Encounter == encounter ? state.EncounterTier : null) ?? Provider.GetCardInfo(templateId)?.StartingTier : null;
            var attributes = ReadAttributes(input["PlayerAttributes"]);
            var rules = Rerolls(input["RerollRules"]);
            int? remaining = (int?)input["RerollsRemaining"], cost = (int?)input["RerollCost"];
            var free = (bool?)input["SelectionIsFree"];
            switch (kind)
            {
                case "sync":
                    var snapshots = new List<RunSkillCardSnapshot>();
                    foreach (var c in cards)
                    {
                        if (!index.TryGetValue(Id(c), out var template)) continue;
                        var owner = Parse<Owner>(Text(c, "Owner"));
                        var section = selection.Contains(Id(c)) ? Section.SelectionSet : Parse<Section>(Text(c, "Section"));
                        var type = Parse<CardType>(Text(c, "Type"));
                        snapshots.Add(new(Id(c), template, type, owner, section, Parse<CardTier>(Text(c, "Tier")),
                            Parse<CardSize>(Text(c, "Size")), ReadAttributes(c["Attributes"]), ReadFacets<CardTag>(c["Tags"]),
                            ReadStrings(c["HiddenTags"]), type == CardType.Skill && owner == Owner.Player && section == Section.None));
                    }
                    tracker.ObserveGameStateSync(new(snapshots, attributes, id, (int?)input["Day"] ?? 1,
                        (int?)input["Hour"] ?? 0, encounter, rules, remaining, cost, free ?? false, EncounterTier: tier));
                    combat = Combat(next);
                    break;
                case "sim":
                    var updates = cards.Select(c => new RunSkillCardUpdate(Id(c), Maybe<CardTier>(c, "Tier"),
                        Maybe<CardSize>(c, "Size"), c["Attributes"] is JArray changes ? Rows(changes).Select(a =>
                            new RunSkillCardAttributeDelta(Id(a, "Name"), Parse<RunSkillAttributeDeltaKind>(Text(a, "DeltaType")),
                                (int?)a["Value"] ?? 0)).ToArray() : null,
                        c["Tags"] == null ? null : ReadFacets<CardTag>(c["Tags"]),
                        c["HiddenTags"] == null ? null : ReadStrings(c["HiddenTags"]), Maybe<Owner>(c, "Owner"),
                        selection.Contains(Id(c)) ? Section.SelectionSet : Maybe<Section>(c, "Section"))).ToArray();
                    var ended = combat != null && next != null && Combat(next) == null;
                    tracker.ObserveGameSim(new(events.Select(Project).OfType<RunSkillGameSimEvent>().ToArray(), id,
                        updates, attributes, (bool?)input["IsRerollCommandResponse"] ?? false, remaining, free, rules,
                        ended, tier, ended ? combat : null, DisplayedRerollCost: cost));
                    if (next != null) combat = Combat(next);
                    break;
                case "combat":
                    var frames = Rows(input["Frames"]).Select(f => new RunSkillCombatSimFrame(
                        Rows(f["Updates"]).Select(a => new RunSkillPlayerAttributeUpdate(Id(a, "AttributeType"),
                            (int)a["PreviousValue"]!, (int)a["CurrentValue"]!)).ToArray(),
                        Rows(f["Events"]).Where(e => Text(e, "Kind") == "EffectExecuted").Select(Effect).ToArray(),
                        Rows(f["Events"]).Where(e => Text(e, "Kind") == "EffectAuraExecuted").Select(AuraEvent).ToArray())).ToArray();
                    tracker.ObserveCombatSim(new(frames, combat == true,
                        Text(input, "Winner") switch { "Player" => true, "Opponent" => false, _ => null }, id, state.EncounterTier));
                    break;
                default: throw new ArgumentException("Unknown run message");
            }
            if (!string.IsNullOrEmpty(id))
            {
                while (state.MessageIds.Count >= 64) state.MessageIds.RemoveAt(0);
                state.MessageIds.Add(key);
            }
            return Result();
        }
    }
}
