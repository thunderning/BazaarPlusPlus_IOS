import assert from "node:assert/strict";
import test from "node:test";
import { projectTemplates } from "../src/panel/catalog-data.mjs";

function makeCard(overrides = {}) {
  return {
    $type: "TCardItem",
    Id: "00000000-0000-0000-0000-000000000001",
    InternalName: "Test Card",
    Type: "Item",
    Size: "Small",
    StartingTier: "Bronze",
    Heroes: ["Vanessa"],
    Tags: ["Tool"],
    HiddenTags: [],
    Tiers: {
      Bronze: { Attributes: {}, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
    },
    Localization: {
      Title: { Key: "k_title", Text: "Test Card" },
      Tooltips: [],
    },
    Abilities: {},
    Auras: {},
    Enchantments: {},
    ...overrides,
  };
}

test("Powder Horn resolves ReloadAmount across all tiers", () => {
  const powderHorn = makeCard({
    Id: "03e4c71d-5317-4c35-a0fb-5348356edc03",
    InternalName: "Powder Horn",
    HiddenTags: ["AmmoReference"],
    Tiers: {
      Bronze: { Attributes: { CooldownMax: 3000, Multicast: 1, ReloadAmount: 1, ReloadTargets: 1 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      Silver: { Attributes: { ReloadAmount: 2 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      Gold: { Attributes: { ReloadAmount: 3 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      Diamond: { Attributes: { ReloadAmount: 4 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
    },
    Localization: {
      Title: { Key: "k_title", Text: "Powder Horn" },
      Tooltips: [{ Content: { Key: "k_tip", Text: "Reload the item to the right {ability.0} Ammo" } }],
    },
    Abilities: {
      "0": { Action: { $type: "TActionCardReload", Value: null, TargetCount: null } },
    },
  });
  const translations = {
    k_title: "火药角",
    k_tip: "装填此物品右侧相邻的物品{ability.0}弹药。",
  };

  const { cards } = projectTemplates([powderHorn], translations);
  assert.deepEqual(
    cards[0].preview.map(tier => tier.effects["0"]),
    [
      "装填此物品右侧相邻的物品1弹药。",
      "装填此物品右侧相邻的物品2弹药。",
      "装填此物品右侧相邻的物品3弹药。",
      "装填此物品右侧相邻的物品4弹药。",
    ]
  );
});

test("TActionCardReload resolves .targets via ReloadTargets", () => {
  const satchel = makeCard({
    InternalName: "Satchel",
    StartingTier: "Silver",
    Tiers: {
      Silver: { Attributes: { ReloadAmount: 1, ReloadTargets: 1 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      Gold: { Attributes: { ReloadTargets: 2 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
    },
    Localization: {
      Title: { Key: "k_title", Text: "Satchel" },
      Tooltips: [{ Content: { Key: "k_tip", Text: "Reload {ability.0.targets} item(s)" } }],
    },
    Abilities: {
      "0": { Action: { $type: "TActionCardReload", Value: null, TargetCount: null } },
    },
  });

  const { cards } = projectTemplates([satchel], {});
  assert.deepEqual(
    cards[0].preview.map(tier => tier.effects["0"]),
    ["Reload 1 item(s)", "Reload 2 item(s)"]
  );
});

test("TActionPlayerRageApply resolves RageApplyAmount", () => {
  const sigil = makeCard({
    InternalName: "Vengeful Sigil",
    StartingTier: "Silver",
    Tiers: {
      Silver: { Attributes: { RageApplyAmount: 5 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      Gold: { Attributes: { RageApplyAmount: 10 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
    },
    Localization: {
      Title: { Key: "k_title", Text: "Vengeful Sigil" },
      Tooltips: [{ Content: { Key: "k_tip", Text: "Gain {ability.0} Rage" } }],
    },
    Abilities: {
      "0": { Action: { $type: "TActionPlayerRageApply", ReferenceValue: null } },
    },
  });

  const { cards } = projectTemplates([sigil], {});
  assert.deepEqual(
    cards[0].preview.map(tier => tier.effects["0"]),
    ["Gain 5 Rage", "Gain 10 Rage"]
  );
});

test("Target-only actions resolve FlyingTargets, DisableTargets, and UpgradeTargets", () => {
  const cases = [
    ["TActionCardFlyingStart", "FlyingTargets", 2],
    ["TActionCardFlyingStop", "FlyingTargets", 3],
    ["TActionCardDisable", "DisableTargets", 1],
    ["TActionCardUpgrade", "UpgradeTargets", 2],
  ];
  for (const [actionType, attrName, count] of cases) {
    const card = makeCard({
      InternalName: actionType,
      Tiers: {
        Bronze: { Attributes: { [attrName]: count }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      },
      Localization: {
        Title: { Key: "k_title", Text: actionType },
        Tooltips: [{ Content: { Key: "k_tip", Text: "Affect {ability.0.targets} item(s)" } }],
      },
      Abilities: {
        "0": { Action: { $type: actionType, TargetCount: null } },
      },
    });
    const { cards } = projectTemplates([card], {});
    assert.equal(cards[0].preview[0].effects["0"], `Affect ${count} item(s)`);
  }
});

test("TActionGameSpawnCards resolves SpawnContext.Limit for fixed and attribute values", () => {
  const safe = makeCard({
    InternalName: "Safe",
    Tiers: {
      Bronze: { Attributes: { SellPrice: 0 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
    },
    Localization: {
      Title: { Key: "k_title", Text: "Safe" },
      Tooltips: [{ Content: { Key: "k_tip", Text: "Get {ability.0} Spare Change" } }],
    },
    Abilities: {
      "0": {
        Action: {
          $type: "TActionGameSpawnCards",
          SpawnContext: { Limit: { $type: "TFixedValue", Value: 3.0 } },
        },
      },
    },
  });
  const chocoholic = makeCard({
    InternalName: "Chocoholic",
    StartingTier: "Gold",
    Tiers: {
      Gold: { Attributes: { Custom_0: 1 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      Diamond: { Attributes: { Custom_0: 2 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
    },
    Localization: {
      Title: { Key: "k_title", Text: "Chocoholic" },
      Tooltips: [{ Content: { Key: "k_tip", Text: "Get {ability.0} Chocolate" } }],
    },
    Abilities: {
      "0": {
        Action: {
          $type: "TActionGameSpawnCards",
          SpawnContext: {
            Limit: {
              $type: "TReferenceValueCardAttribute",
              AttributeType: "Custom_0",
              Target: { $type: "TTargetCardSelf" },
            },
          },
        },
      },
    },
  });

  const { cards } = projectTemplates([safe, chocoholic], {});
  assert.equal(cards[0].preview[0].effects["0"], "Get 3 Spare Change");
  assert.deepEqual(
    cards[1].preview.map(tier => tier.effects["0"]),
    ["Get 1 Chocolate", "Get 2 Chocolate"]
  );
});

test("Singular .target accessor and ?? fallback tokens resolve cleanly", () => {
  const card = makeCard({
    InternalName: "Combo Test",
    Tiers: {
      Bronze: { Attributes: { PoisonApplyAmount: 4 }, AbilityIds: [], AuraIds: [], TooltipIds: [] },
    },
    Enchantments: {
      Icy: {
        Attributes: { FreezeTargets: 1, FreezeAmount: 1000 },
        Abilities: {
          e1: { Action: { $type: "TActionCardFreeze", Value: null, TargetCount: null } },
        },
        Auras: {},
        Localization: {
          Tooltips: [{ Content: { Key: "k_icy", Text: "Freeze {ability.e1.target} items {ability.e1} second(s)" } }],
        },
      },
      Fiery: {
        Attributes: { BurnApplyAmount: 0 },
        Abilities: {
          e1: { Action: { $type: "TActionPlayerBurnApply", ReferenceValue: null } },
        },
        Auras: {
          e2: {
            Action: {
              $type: "TAuraActionCardModifyAttribute",
              AttributeType: "BurnApplyAmount",
              Operation: "Add",
              Value: {
                $type: "TReferenceValueCardAttribute",
                AttributeType: "PoisonApplyAmount",
                Target: { $type: "TTargetCardSelf" },
                Modifier: { ModifyMode: "Multiply", Value: { $type: "TFixedValue", Value: 1.0 }, ShouldRound: true },
              },
            },
          },
        },
        Localization: {
          Tooltips: [{ Content: { Key: "k_fiery", Text: "Burn {ability.e1 ?? aura.e2} and keep {nonmatching.token}" } }],
        },
      },
    },
  });

  const { cards } = projectTemplates([card], {});
  assert.equal(cards[0].enchantments.Icy.preview[0].effects["0"], "Freeze 1 items 1 second(s)");
  assert.equal(cards[0].enchantments.Fiery.preview[0].effects["0"], "Burn 4 and keep {nonmatching.token}");
});
