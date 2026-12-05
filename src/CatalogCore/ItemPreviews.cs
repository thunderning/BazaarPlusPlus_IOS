using System.Runtime.InteropServices.JavaScript;
using System.Text.Json;
using BazaarPlusPlus.Core.Cards;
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
        var ids = JsonSerializer.Deserialize<Guid[]>(json, Json);
        var pedestal = ChoiceScreenPedestalResolver.Resolve(ids);
        return JsonSerializer.Serialize(new
        {
            kind = pedestal.Kind.ToString(),
            enchantments = pedestal.EnchantmentTypeNames,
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

        if (input.TryGetValue("CooldownMax", out var cooldown) &&
            cooldown is { Current: > 0, Base: > 0, Next: > 0 } &&
            input.TryGetValue("PercentCooldownReduction", out var reduction))
        {
            var multipliers = new UpgradePreviewMultipliers(
                UpgradePreviewValueMath.CooldownMultiplier(reduction.Current ?? 0),
                UpgradePreviewValueMath.CooldownMultiplier(projected.GetValueOrDefault("PercentCooldownReduction")));
            if (UpgradePreviewValueMath.TryApplyMultipliers(cooldown.Current, cooldown.Base,
                cooldown.Next.Value, multipliers, out var seconds))
                projected["CooldownMax"] = seconds;
        }
        return JsonSerializer.Serialize(projected, Json);
    }

    [JSExport]
    public static string FormatItemUpgrade(string currentTier, string nextTier, string current, string next)
    {
        var before = new CollectionTierTooltipText(Facet<CardTier>(currentTier), current);
        var after = new CollectionTierTooltipText(Facet<CardTier>(nextTier), next);
        var beforeLines = current.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var afterLines = next.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (beforeLines.Length != afterLines.Length)
            return current.Length == 0 ? next : current + "\n↓\n" + next;

        return string.Join("\n", beforeLines.Zip(afterLines, (left, right) =>
        {
            var combined = CollectionTierTooltipTextMerger.Merge(
                [new(before.Tier, left), new(after.Tier, right)], keepValuesTogether: true);
            return combined == left && left != right ? left + "\n↓\n" + right : combined;
        }));
    }

    private sealed record AttributeValues(int? Current, int? Base, int? Next);
}
