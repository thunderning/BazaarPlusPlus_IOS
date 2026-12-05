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
    [JSExport]
    public static string ItemPreviewScene(string json)
    {
        var scene = JsonSerializer.Deserialize<PedestalInput>(json, Json)
            ?? throw new JsonException("Missing preview scene");
        var active = ChoiceScreenPedestalResolver.Resolve([scene.Current ?? Guid.Empty]);
        var pedestal = active.Kind == ChoiceScreenPedestalKind.None
            ? ChoiceScreenPedestalResolver.Resolve(scene.Offers) : active;
        const PreviewVisibilityMode mode = PreviewVisibilityMode.AutoOnPedestalChoice;
        return JsonSerializer.Serialize(new
        {
            upgradeDefault = pedestal.Kind == ChoiceScreenPedestalKind.Upgrade,
            enchantDefault = EnchantPreviewVisibility.Shows(mode, pedestal),
            enchantments = EnchantPreviewVisibility.Restriction(mode, pedestal) ?? [],
            colors = Enum.GetNames<CardEnchantment>()
                .ToDictionary(name => name, ItemEnchantPreviewText.ColorHex),
        }, Json);
    }

    [JSExport]
    public static string ProjectItemUpgrade(string json)
    {
        var input = JsonSerializer.Deserialize<Dictionary<string, AttributeValues>>(json, Json)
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
        return JsonSerializer.Serialize(projected, Json);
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

        return string.Join("\n", beforeLines.Zip(afterLines, (left, right) =>
        {
            var combined = CollectionTierTooltipTextMerger.Merge(
                [new(from, left), new(to, right)], keepValuesTogether: true);
            return combined == left && left != right ? left + "\n↓\n" + right : combined;
        }));
    }

    private sealed record PedestalInput(Guid? Current, Guid[] Offers);
    private sealed record AttributeValues(int? Current, int? Base, int? Next,
        float? CurrentMultiplier, float? NextMultiplier);
}
