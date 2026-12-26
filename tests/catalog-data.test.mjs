import assert from "node:assert/strict";
import test from "node:test";
import { enchantmentLabel, projectTemplates } from "../src/panel/catalog-data.mjs";
import { catalogLabels } from "../src/panel/catalog-panel.mjs";

test("catalog filter labels retain Chinese defaults when translations repeat the filter keys", () => {
  const expected = {
    Quest: "任务", QuestReference: "任务相关", FlyingReference: "飞行相关", HasteReference: "加速相关",
    CooldownReference: "冷却相关", SlowReference: "减速相关", FreezeReference: "冻结相关",
    DamageReference: "伤害相关", ShieldReference: "护盾相关", HealReference: "治疗相关",
    HealthReference: "生命值相关", BurnReference: "灼烧相关", PoisonReference: "剧毒相关",
    RegenReference: "生命再生相关", CritReference: "暴击相关", AmmoReference: "弹药相关",
    RageReference: "怒火相关", TempoReference: "节奏相关", EconomyReference: "经济相关", PotionReference: "药水相关",
  };
  const fallback = Object.fromEntries(Object.keys(expected).map(key => [key, key]));
  for (const labels of [catalogLabels(), catalogLabels(fallback)]) {
    for (const [key, value] of Object.entries(expected)) assert.equal(labels[key], value, key);
  }
  assert.equal(catalogLabels({ Quest: "任務" }).Quest, "任務");
  assert.equal(catalogLabels({ Quest: "" }).Quest, "任务");
});

test("history resolves saved enchantment names without treating unrelated tags as enchants", () => {
  const labels = { Icy: "寒冰", Toxic: "毒素", Freeze: "冻结" };
  assert.equal(enchantmentLabel("Icy", labels), "寒冰");
  assert.equal(enchantmentLabel(" toxic ", labels), "毒素");
  assert.equal(enchantmentLabel("Icy", { Icy: "Glacé" }), "Glacé");
  assert.equal(enchantmentLabel("Tiny", labels), "微型");
  assert.equal(enchantmentLabel("Mystical"), "神秘");
  assert.equal(enchantmentLabel("Ethereal"), "空灵");
  for (const raw of ["Freeze", "寒冰", "New_Enchant", "Heavy-Fiery", "toString"]) {
    assert.equal(enchantmentLabel(raw, labels), raw);
  }
  for (const absent of [null, undefined, "", "None"]) assert.equal(enchantmentLabel(absent, labels), "");
});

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

test("Flashpoint Fuse appends localized and English Burn unit across tiers and searchDetails", () => {
  const flashpointFuse = makeCard({
    $type: "TCardSkill",
    Id: "f9b262a7-73fc-43b0-ad69-da351e927829",
    InternalName: "Flashpoint Fuse",
    Type: "Skill",
    Size: "Medium",
    StartingTier: "Silver",
    Heroes: ["Vanessa", "Karnok", "Mak"],
    Tags: [],
    HiddenTags: ["Ammo", "BurnReference"],
    Tiers: {
      Silver: { Attributes: { Custom_0: 1 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      Gold: { Attributes: { Custom_0: 2 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
      Diamond: { Attributes: { Custom_0: 3 }, AbilityIds: ["0"], AuraIds: [], TooltipIds: [0] },
    },
    Localization: {
      Title: { Key: "k_title", Text: "Flashpoint Fuse" },
      Tooltips: [{ Content: { Key: "k_tip", Text: "When you use an Ammo item, your items gain {ability.0}" } }],
    },
    Abilities: {
      "0": {
        Action: {
          $type: "TActionCardModifyAttribute",
          AttributeType: "BurnApplyAmount",
          Operation: "Add",
          Value: {
            $type: "TReferenceValueCardAttribute",
            AttributeType: "Custom_0",
            Target: { $type: "TTargetCardSelf" },
          },
        },
      },
    },
  });

  const zh = projectTemplates([flashpointFuse], {
    k_title: "闪点引信",
    k_tip: "当你使用弹药物品时，己方物品获得{ability.0}",
  }).cards[0];
  assert.deepEqual(
    zh.preview.map(tier => tier.effects["0"]),
    [
      "当你使用弹药物品时，己方物品获得1灼烧",
      "当你使用弹药物品时，己方物品获得2灼烧",
      "当你使用弹药物品时，己方物品获得3灼烧",
    ]
  );
  assert.ok(zh.searchDetails.includes("当你使用弹药物品时，己方物品获得1灼烧"));
  assert.ok(zh.searchDetails.includes("When you use an Ammo item, your items gain 1 Burn"));

  const en = projectTemplates([flashpointFuse], {}).cards[0];
  assert.deepEqual(
    en.preview.map(tier => tier.effects["0"]),
    [
      "When you use an Ammo item, your items gain 1 Burn",
      "When you use an Ammo item, your items gain 2 Burn",
      "When you use an Ammo item, your items gain 3 Burn",
    ]
  );
});

test("ModifyAttribute tokens append units across conjunctions, punctuation, auras, .mod, and enchantments", () => {
  const chapeau = makeCard({
    InternalName: "Apropos Chapeau",
    Tiers: {
      Bronze: {
        Attributes: { Custom_0: 10, Custom_1: 10, Custom_2: 10 },
        AbilityIds: ["0", "1", "2"],
        AuraIds: [],
        TooltipIds: [0],
      },
    },
    Localization: {
      Title: { Key: "k_title", Text: "Apropos Chapeau" },
      Tooltips: [{ Content: { Key: "k_tip", Text: "Your items gain {ability.0}, {ability.1} and {ability.2}" } }],
    },
    Abilities: {
      "0": { Action: { $type: "TActionCardModifyAttribute", AttributeType: "DamageAmount", Value: { $type: "TFixedValue", Value: 10 } } },
      "1": { Action: { $type: "TActionCardModifyAttribute", AttributeType: "ShieldApplyAmount", Value: { $type: "TFixedValue", Value: 10 } } },
      "2": { Action: { $type: "TActionCardModifyAttribute", AttributeType: "HealAmount", Value: { $type: "TFixedValue", Value: 10 } } },
    },
  });

  const warChef = makeCard({
    InternalName: "War Chef",
    Tiers: {
      Bronze: { Attributes: {}, AbilityIds: [], AuraIds: ["0"], TooltipIds: [0] },
    },
    Localization: {
      Title: { Key: "k_wc_title", Text: "War Chef" },
      Tooltips: [{ Content: { Key: "k_wc_tip", Text: "Your items have +{aura.0.mod} for each Food you have [{aura.0}]" } }],
    },
    Auras: {
      "0": {
        Action: {
          $type: "TAuraActionCardModifyAttribute",
          AttributeType: "ShieldApplyAmount",
          Value: {
            $type: "TReferenceValueCardCount",
            Modifier: { ModifyMode: "Multiply", Value: { $type: "TFixedValue", Value: 10 } },
          },
        },
      },
    },
  });

  const eagleTalisman = makeCard({
    InternalName: "Eagle Talisman",
    Tiers: {
      Bronze: { Attributes: { Custom_0: 24 }, AbilityIds: [], AuraIds: [], TooltipIds: [] },
    },
    Enchantments: {
      Shielded: {
        Attributes: {},
        Abilities: {
          e1: { Action: { $type: "TActionCardModifyAttribute", AttributeType: "ShieldApplyAmount", Value: { $type: "TFixedValue", Value: 5 } } },
        },
        Auras: {},
        Localization: {
          Tooltips: [{ Content: { Key: "k_e_shield", Text: "When you sell this, your leftmost Shield item gains +{ability.e1}" } }],
        },
      },
      Toxic: {
        Attributes: {},
        Abilities: {
          e1: {
            Action: {
              $type: "TActionCardModifyAttribute",
              AttributeType: "PoisonApplyAmount",
              Value: {
                $type: "TReferenceValueCardAttribute",
                AttributeType: "Custom_0",
                Target: { $type: "TTargetCardSelf" },
                Modifier: { ModifyMode: "Multiply", Value: { $type: "TFixedValue", Value: 0.2 }, ShouldRound: false },
              },
            },
          },
        },
        Auras: {},
        Localization: {
          Tooltips: [{ Content: { Key: "k_e_toxic", Text: "When you sell this, your leftmost Poison item gains {ability.e1}." } }],
        },
      },
    },
  });

  const translations = {
    k_title: "华丽巫师帽",
    k_tip: "己方物品获得{ability.0}、{ability.1}和{ability.2}",
    k_wc_title: "战地厨师",
    k_wc_tip: "己方每拥有一件食物，己方物品就+{aura.0.mod} [{aura.0}]",
    k_e_shield: "出售此物品时，最左侧的护盾物品+{ability.e1}",
    k_e_toxic: "出售此物品时，己方最左侧的剧毒物品获得{ability.e1}。",
  };

  const { cards } = projectTemplates([chapeau, warChef, eagleTalisman], translations);
  assert.equal(cards[0].preview[0].effects["0"], "己方物品获得10伤害、10护盾和10治疗");
  assert.equal(cards[1].preview[0].effects["0"], "己方每拥有一件食物，己方物品就+10护盾 [?]");
  assert.equal(cards[2].enchantments.Shielded.preview[0].effects["0"], "出售此物品时，最左侧的护盾物品+5护盾");
  assert.equal(cards[2].enchantments.Toxic.preview[0].effects["0"], "出售此物品时，己方最左侧的剧毒物品获得4.8剧毒。");
});

test("ModifyAttribute does not duplicate units already present before or after placeholder", () => {
  const card = makeCard({
    InternalName: "No Duplicate Units",
    Tiers: {
      Bronze: { Attributes: { RegenApplyAmount: 2 }, AbilityIds: ["0", "1", "2", "3", "4", "5"], AuraIds: ["0"], TooltipIds: [0, 1, 2, 3, 4, 5, 6] },
    },
    Localization: {
      Title: { Key: "k_title", Text: "No Duplicate Units" },
      Tooltips: [
        { Content: { Key: "k_0", Text: "Adjacent items gain {ability.0}% Crit Chance" } },
        { Content: { Key: "k_1", Text: "This permanently gains {ability.1} Value" } },
        { Content: { Key: "k_2", Text: "Your items permanently gain {ability.2} Damage" } },
        { Content: { Key: "k_3", Text: "Your items gain +{ability.3} Burn" } },
        { Content: { Key: "k_4", Text: "Regen {ability.4}" } },
        { Content: { Key: "k_5", Text: "This gains {ability.5} bonus" } },
        { Content: { Key: "k_6", Text: "Heal equal to {aura.0.mod} times your items' Value" } },
      ],
    },
    Abilities: {
      "0": { Action: { $type: "TActionCardModifyAttribute", AttributeType: "CritChance", Value: { $type: "TFixedValue", Value: 5 } } },
      "1": { Action: { $type: "TActionCardModifyAttribute", AttributeType: "SellPrice", Value: { $type: "TFixedValue", Value: 1 } } },
      "2": { Action: { $type: "TActionCardModifyAttribute", AttributeType: "DamageAmount", Value: { $type: "TFixedValue", Value: 3 } } },
      "3": { Action: { $type: "TActionCardModifyAttribute", AttributeType: "BurnApplyAmount", Value: { $type: "TFixedValue", Value: 2 } } },
      "4": { Action: { $type: "TActionPlayerRegenApply", ReferenceValue: null } },
      "5": { Action: { $type: "TActionCardModifyAttribute", AttributeType: "Custom_0", Value: { $type: "TFixedValue", Value: 1 } } },
    },
    Auras: {
      "0": {
        Action: {
          $type: "TAuraActionCardModifyAttribute",
          AttributeType: "HealAmount",
          Value: { $type: "TReferenceValueCardAttribute", Modifier: { ModifyMode: "Multiply", Value: { $type: "TFixedValue", Value: 2 } } },
        },
      },
    },
  });

  const translations = {
    k_0: "相邻物品获得{ability.0}%暴击率",
    k_1: "此物品的价值永久提升{ability.1}",
    k_2: "己方物品的伤害永久提升{ability.2}",
    k_3: "己方物品+{ability.3}灼烧",
    k_4: "生命再生量提高{ability.4}",
    k_5: "此物品的加成+{ability.5}",
    k_6: "获得治疗，等量于己方物品价值的{aura.0.mod}倍",
  };

  const zh = projectTemplates([card], translations).cards[0].preview[0].effects;
  assert.deepEqual(zh, {
    "0": "相邻物品获得5%暴击率",
    "1": "此物品的价值永久提升1",
    "2": "己方物品的伤害永久提升3",
    "3": "己方物品+2灼烧",
    "4": "生命再生量提高2",
    "5": "此物品的加成+1",
    "6": "获得治疗，等量于己方物品价值的2倍",
  });

  const en = projectTemplates([card], {}).cards[0].preview[0].effects;
  assert.deepEqual(en, {
    "0": "Adjacent items gain 5% Crit Chance",
    "1": "This permanently gains 1 Value",
    "2": "Your items permanently gain 3 Damage",
    "3": "Your items gain +2 Burn",
    "4": "Regen 2",
    "5": "This gains 1 bonus",
    "6": "Heal equal to 2 times your items' Value",
  });
});

test("Aerial Turret converts flat cooldown milliseconds before rendering each tier", () => {
  const action = (AttributeType, Value, Operation = "Add") => ({
    Action: { $type: "TActionCardModifyAttribute", AttributeType, Operation,
      Value: { $type: "TFixedValue", Value } },
  });
  const card = makeCard({
    Id: "c984adcc-6a42-4b0b-a964-fd64fd2fdaa7", InternalName: "Aerial Turret",
    Localization: { Title: { Text: "Aerial Turret" }, Tooltips: [
      { Content: { Key: "line", Text: "Reduce this item's Cooldown by {ability.1} second" } },
      { Content: { Text: "{ability.2}% / {ability.3} / {ability.4} / {ability.5}" } },
    ] },
    Tiers: { Bronze: { Attributes: { CooldownMax: 7000 }, TooltipIds: [0, 1] },
      Silver: { Attributes: {}, TooltipIds: [0, 1] } },
    Abilities: { 1: action("FlatCooldownReduction", 1000), 2: action("PercentCooldownReduction", 25),
      3: action("FlatCooldownReduction", 250), 4: action("FlatCooldownReduction", 2, "Multiply"),
      5: action("Other", 1000) },
  });
  const [turret] = projectTemplates([card], { line: "此物品的冷却时间缩短{ability.1}秒" }).cards;
  for (const row of turret.preview) {
    assert.equal(row.cooldown, 7000);
    assert.equal(row.effects[0], "此物品的冷却时间缩短1秒");
    assert.equal(row.effects[1], "25% / 0.25 / 2 / 1000");
  }
  assert.ok(turret.searchDetails.includes("Reduce this item's Cooldown by 1 second"));
});

test("catalog keeps Legendary after Diamond and ignores unknown tiers", () => {
  const tier = makeCard().Tiers.Bronze;
  const { cards } = projectTemplates([makeCard({ Tiers: {
    Legendary: tier, Mythic: tier, Diamond: tier, Gold: tier, Silver: tier, Bronze: tier,
  } })], {});
  assert.deepEqual(cards[0].preview.map(row => row.tier),
    ["Bronze", "Silver", "Gold", "Diamond", "Legendary"]);
});

function baseCard(Id, overrides = {}) {
  return { Id, $type: "TCardItem", Type: "Item", StartingTier: "Bronze",
    Tiers: { Bronze: { AbilityIds: ["a"], AuraIds: ["b"] } }, ...overrides };
}

function auraAction(AttributeType, Value = 1) {
  return { $type: "TAuraActionCardModifyAttribute", AttributeType, Operation: "Add",
    Value: { $type: "TFixedValue", Value } };
}

test("base disable actions and disabled triggers count as destruction", () => {
  const cards = [
    { Action: { $type: "TActionAnd", Actions: [{ $type: "TActionCardDisable" }] } },
    { Trigger: { $type: "TTriggerOr", Triggers: [{ $type: "TTriggerOnCardDisabled" }] } },
    { Trigger: { $type: "TTriggerOnCardRepaired" } },
  ].map((a, i) => baseCard(String(i), { Abilities: { a } }));
  assert.deepEqual(projectTemplates(cards, {}).cards.map(c => c.mechanics), [["Destroy"], ["Destroy"], []]);
});

test("only active positive fixed additive immunity auras count, including on multicast cards", () => {
  const action = auraAction("DestroyImmunity");
  const cards = [action, auraAction("DestroyImmunity", 0), auraAction("DestroyImmunity", -1),
    { ...action, Operation: "Multiply" }, { ...action, Value: { $type: "TReferenceValue", Value: 1 } },
    null].map((Action, i) => baseCard(String(i), {
      Tiers: { Gold: { Attributes: { Multicast: 2 }, AuraIds: ["b"] } },
      Auras: { b: { Action }, enchant: { Action: action } }, Enchantments: { Radiant: { AuraIds: ["enchant"] } },
    }));
  assert.deepEqual(projectTemplates(cards, {}).cards.map(c => c.mechanics),
    [["Destroy", "Multicast"], ...Array(5).fill(["Multicast"])]);
});

test("music notes index base skill and item IDs only, independent of order and names", () => {
  const id = Id => ({ $type: "TCardConditionalId", Id });
  const enchanted = { $type: "TCardConditionalHasEnchantment" };
  const and = (...Conditions) => ({ $type: "TCardConditionalAnd", Conditions });
  function note(target, skill, value = 1) {
    return { $type: "TCardMusicNoteSocketEffect", Id: "note", Tiers: { Gold: { AuraIds: ["a"] } },
      Auras: { a: { Action: { ...auraAction("Multicast", value), Target: { Conditions: target } },
        Prerequisites: [{ $type: "TPrerequisiteCardCount", Subject: { Conditions: skill } }] } } };
  }
  const skills = Array.from("ABCDEFG", key => baseCard(key, { $type: "TCardSkill", Type: "Skill" }));
  const disabled = note(id("x"));
  disabled.Tiers.Gold.AuraIds = [];
  const templates = [...skills, baseCard("harp"), baseCard("x"), baseCard("y"),
    ...skills.map(c => note(undefined, id(c.Id.toLowerCase()))),
    note(and(id("HARP"), { ...enchanted, IsNot: true }, { ...id("x"), IsNot: true })),
    note(and(id("x"), enchanted), id("y")), note(id("x"), and(id("y"), and(enchanted))),
    note(id("x"), id("y"), 0), note(id("x"), id("y"), -1), disabled];
  assert.deepEqual(projectTemplates(templates, {}).cards.map(c => c.mechanics),
    [...Array(8).fill(["Multicast"]), [], []]);
});
