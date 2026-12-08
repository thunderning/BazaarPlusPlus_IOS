using System.Runtime.InteropServices.JavaScript;
using System.Text.Json;
using BazaarPlusPlus.Core.Cards;
using BazaarPlusPlus.Core.Config;
using BazaarPlusPlus.Core.GameState;
using BazaarPlusPlus.Game.CollectionPanel.Tooltips;
using BazaarPlusPlus.Game.ItemEnchantPreview;
using BazaarPlusPlus.Game.Tooltips;

namespace BazaarCatalog;

public static partial class Program
{
    private static readonly Dictionary<string, string> EnchantmentColors =
        Enum.GetNames<CardEnchantment>().ToDictionary(name => name, ItemEnchantPreviewText.ColorHex);

    [JSExport]
    public static string ItemPreviewScene(string json)
    {
        var scene = JsonSerializer.Deserialize(json, CatalogJsonContext.Default.PedestalInput)
            ?? throw new JsonException("Missing preview scene");
        var active = ChoiceScreenPedestalResolver.Resolve([scene.Current ?? Guid.Empty]);
        var pedestal = active.Kind == ChoiceScreenPedestalKind.None
            ? ChoiceScreenPedestalResolver.Resolve(scene.Offers) : active;
        const PreviewVisibilityMode mode = PreviewVisibilityMode.AutoOnPedestalChoice;
        var restriction = EnchantPreviewVisibility.Restriction(mode, pedestal);
        var restrictedNames = restriction is null ? [] : restriction.ToArray();
        var output = new ItemPreviewSceneOutput(
            pedestal.Kind == ChoiceScreenPedestalKind.Upgrade,
            EnchantPreviewVisibility.Shows(mode, pedestal),
            restrictedNames,
            EnchantmentColors);
        return JsonSerializer.Serialize(output, CatalogJsonContext.Default.ItemPreviewSceneOutput);
    }

    [JSExport]
    public static string ProjectItemUpgrade(string json)
    {
        var input = JsonSerializer.Deserialize(json, CatalogJsonContext.Default.DictionaryStringAttributeValues)
            ?? throw new JsonException("Missing upgrade attributes");
        var projected = new Dictionary<string, int>();
        foreach (var (name, values) in input)
        {
            if (values.Next is not { } next)
            {
                if (values.Current is { } current) projected[name] = current;
                continue;
            }
            projected[name] = values.Current is { } live
                ? UpgradePreviewValueMath.ProjectAttribute(live, values.Base, next)
                : next;
        }

        foreach (var (name, values) in input)
        {
            if (values.Next is not { } next) continue;
            var multipliers = new UpgradePreviewMultipliers(values.CurrentMultiplier ?? 1, values.NextMultiplier ?? 1);
            if (name == "CooldownMax" && input.TryGetValue("PercentCooldownReduction", out var reduction))
                multipliers = multipliers.Times(new UpgradePreviewMultipliers(
                    UpgradePreviewValueMath.CooldownMultiplier(reduction.Current ?? 0),
                    UpgradePreviewValueMath.CooldownMultiplier(projected.GetValueOrDefault("PercentCooldownReduction"))));
            if (UpgradePreviewValueMath.TryApplyMultipliers(values.Current, values.Base, next,
                multipliers, out var effective))
                projected[name] = effective;
        }
        return JsonSerializer.Serialize(projected, CatalogJsonContext.Default.DictionaryStringInt32);
    }

    [JSExport]
    public static string FormatItemUpgrade(string currentTier, string nextTier, string current, string next)
    {
        if (!TryFacet(currentTier, out CardTier from) || !TryFacet(nextTier, out CardTier to))
            return current + "\n↓\n" + next;
        var beforeLines = current.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var afterLines = next.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (beforeLines.Length != afterLines.Length)
            return current.Length == 0 ? next : current + "\n↓\n" + next;

        var results = new string[beforeLines.Length];
        for (var i = 0; i < beforeLines.Length; i++)
        {
            var left = beforeLines[i];
            var right = afterLines[i];
            var combined = CollectionTierTooltipTextMerger.Merge(
                [new(from, left), new(to, right)], keepValuesTogether: true);
            results[i] = combined == left && left != right ? left + "\n↓\n" + right : combined;
        }
        return string.Join("\n", results);
    }

    [JSExport]
    public static string FormatInlineItemUpgrade(string currentTier, string nextTier, string current, string next)
    {
        if (!TryFacet(currentTier, out CardTier from) || !TryFacet(nextTier, out CardTier to))
            return "[]";
        var before = current.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var after = next.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (before.Length != after.Length)
            return "[]";

        var diffs = new List<InlineUpgradeDiff>(before.Length);
        for (var i = 0; i < before.Length; i++)
        {
            var original = before[i];
            var target = after[i];
            var preview = CollectionTierTooltipTextMerger.Merge(
                [new(from, original), new(to, target)], keepValuesTogether: true);
            if (preview == original && original != target)
                preview = original + "\n↓\n" + target;
            if (preview != original && !preview.Contains('\n'))
                diffs.Add(new InlineUpgradeDiff(original, preview));
        }
        return JsonSerializer.Serialize(diffs.ToArray(), CatalogJsonContext.Default.InlineUpgradeDiffArray);
    }
}
