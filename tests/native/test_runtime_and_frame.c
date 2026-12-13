#include "../../src/ios/GameFrameSchedule.h"
#include "../../src/ios/UnityRuntimeCache.h"

#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static void TestUnityRuntimeCacheClasses(void) {
    UnityRuntimeCache cache;
    UnityRuntimeCacheInit(&cache);

    void *klass = NULL;
    assert(UnityCacheFindClass(&cache, "TheBazaar", "Data", &klass) == UNITY_CACHE_ABSENT);

    // Transient stack buffers must be copied safely into the cache's owned arena.
    char nsBuf[32];
    char nameBuf[32];
    snprintf(nsBuf, sizeof(nsBuf), "TheBazaar");
    snprintf(nameBuf, sizeof(nameBuf), "Data");
    void *fakeDataClass = (void *)(uintptr_t)0x1001;
    UnityCachePutClass(&cache, nsBuf, nameBuf, fakeDataClass, true);
    memset(nsBuf, 'X', sizeof(nsBuf));
    memset(nameBuf, 'Y', sizeof(nameBuf));

    assert(UnityCacheFindClass(&cache, "TheBazaar", "Data", &klass) == UNITY_CACHE_HIT);
    assert(klass == fakeDataClass);

    // Negative caching must return UNITY_CACHE_MISS.
    UnityCachePutClass(&cache, "", "MissingType", NULL, false);
    klass = (void *)(uintptr_t)0xDEAD;
    assert(UnityCacheFindClass(&cache, "", "MissingType", &klass) == UNITY_CACHE_MISS);
    assert(klass == NULL);

    // Growth beyond initial capacity (64) with mixed hits and negative misses.
    for (int i = 0; i < 160; i++) {
        char nm[32];
        snprintf(nm, sizeof(nm), "Class_%d", i);
        if (i % 3 == 0) {
            UnityCachePutClass(&cache, "NS", nm, NULL, false);
        } else {
            UnityCachePutClass(&cache, "NS", nm, (void *)(uintptr_t)(0x2000 + i), true);
        }
    }
    for (int i = 0; i < 160; i++) {
        char nm[32];
        snprintf(nm, sizeof(nm), "Class_%d", i);
        void *got = NULL;
        UnityCacheLookupResult r = UnityCacheFindClass(&cache, "NS", nm, &got);
        if (i % 3 == 0) {
            assert(r == UNITY_CACHE_MISS);
            assert(got == NULL);
        } else {
            assert(r == UNITY_CACHE_HIT);
            assert(got == (void *)(uintptr_t)(0x2000 + i));
        }
    }
    assert(UnityCacheFindClass(&cache, "TheBazaar", "Data", &klass) == UNITY_CACHE_HIT);
    assert(klass == fakeDataClass);

    UnityRuntimeCacheDestroy(&cache);
}

static void TestUnityRuntimeCacheMethodsAndOverloads(void) {
    UnityRuntimeCache cache;
    UnityRuntimeCacheInit(&cache);

    const void *clsA = (const void *)(uintptr_t)0xA000;
    const void *meth0 = (const void *)(uintptr_t)0xB000;
    const void *meth2 = (const void *)(uintptr_t)0xB002;

    assert(UnityCacheFindMethod(&cache, clsA, "ForceMeshUpdate", 0, NULL) == UNITY_CACHE_ABSENT);
    UnityCachePutMethod(&cache, clsA, "ForceMeshUpdate", 0, meth0, true);
    UnityCachePutMethod(&cache, clsA, "ForceMeshUpdate", 2, meth2, true);
    UnityCachePutMethod(&cache, clsA, "ForceMeshUpdate", 1, NULL, false);

    const void *got = NULL;
    assert(UnityCacheFindMethod(&cache, clsA, "ForceMeshUpdate", 0, &got) == UNITY_CACHE_HIT && got == meth0);
    assert(UnityCacheFindMethod(&cache, clsA, "ForceMeshUpdate", 2, &got) == UNITY_CACHE_HIT && got == meth2);
    assert(UnityCacheFindMethod(&cache, clsA, "ForceMeshUpdate", 1, &got) == UNITY_CACHE_MISS && got == NULL);

    const void *paramStr = (const void *)(uintptr_t)0xC001;
    const void *paramVec3 = (const void *)(uintptr_t)0xC002;
    const void *ovStr = (const void *)(uintptr_t)0xD001;
    const void *ovVec3 = (const void *)(uintptr_t)0xD002;
    const void *ovIdx1 = (const void *)(uintptr_t)0xD003;

    UnityCachePutOverload(&cache, clsA, "OverloadOp", 2, 0, paramStr, ovStr, true);
    UnityCachePutOverload(&cache, clsA, "OverloadOp", 2, 0, paramVec3, ovVec3, true);
    UnityCachePutOverload(&cache, clsA, "OverloadOp", 2, 1, paramStr, ovIdx1, true);
    UnityCachePutOverload(&cache, clsA, "OverloadOp", 3, 0, paramStr, NULL, false);

    assert(UnityCacheFindOverload(&cache, clsA, "OverloadOp", 2, 0, paramStr, &got) == UNITY_CACHE_HIT && got == ovStr);
    assert(UnityCacheFindOverload(&cache, clsA, "OverloadOp", 2, 0, paramVec3, &got) == UNITY_CACHE_HIT && got == ovVec3);
    assert(UnityCacheFindOverload(&cache, clsA, "OverloadOp", 2, 1, paramStr, &got) == UNITY_CACHE_HIT && got == ovIdx1);
    assert(UnityCacheFindOverload(&cache, clsA, "OverloadOp", 3, 0, paramStr, &got) == UNITY_CACHE_MISS && got == NULL);

    UnityRuntimeCacheDestroy(&cache);
}

static void TestUnityRuntimeCacheFieldsStaticPropsEnums(void) {
    UnityRuntimeCache cache;
    UnityRuntimeCacheInit(&cache);

    const void *cls = (const void *)(uintptr_t)0xE100;
    UnityCachedField f = {
        .field = (void *)(uintptr_t)0xF001,
        .offset = 0x28,
        .kind = UNITY_FIELD_KIND_FLOAT,
        .isStatic = 0,
        .ownerIsValue = 0,
        .fieldIsValue = 1,
        .valueSize = 4,
    };
    UnityCachePutField(&cache, cls, "_lastNewTooltipShownTime", &f, true);
    UnityCachePutField(&cache, cls, "_absentField", NULL, false);

    UnityCachedField fGot;
    assert(UnityCacheFindField(&cache, cls, "_lastNewTooltipShownTime", &fGot) == UNITY_CACHE_HIT);
    assert(fGot.offset == 0x28 && fGot.kind == UNITY_FIELD_KIND_FLOAT && fGot.valueSize == 4);
    assert(UnityCacheFindField(&cache, cls, "_absentField", &fGot) == UNITY_CACHE_MISS);

    UnityCachedStaticProp sp1 = {
        .backingField = (void *)(uintptr_t)0xF101,
        .getter = NULL,
        .kind = UNITY_STATIC_PROP_BACKING_REF,
        .hasCctor = 1,
    };
    UnityCachedStaticProp sp2 = {
        .backingField = NULL,
        .getter = (const void *)(uintptr_t)0xF202,
        .kind = UNITY_STATIC_PROP_GETTER,
        .hasCctor = 0,
    };
    UnityCachePutStaticProp(&cache, cls, "CurrentState", &sp1, true);
    UnityCachePutStaticProp(&cache, cls, "TimeScale", &sp2, true);
    UnityCachePutStaticProp(&cache, cls, "Missing", NULL, false);

    UnityCachedStaticProp spGot;
    assert(UnityCacheFindStaticProp(&cache, cls, "CurrentState", &spGot) == UNITY_CACHE_HIT);
    assert(spGot.kind == UNITY_STATIC_PROP_BACKING_REF && spGot.backingField == sp1.backingField && spGot.hasCctor == 1);
    assert(UnityCacheFindStaticProp(&cache, cls, "TimeScale", &spGot) == UNITY_CACHE_HIT);
    assert(spGot.kind == UNITY_STATIC_PROP_GETTER && spGot.getter == sp2.getter && spGot.hasCctor == 0);
    assert(UnityCacheFindStaticProp(&cache, cls, "Missing", &spGot) == UNITY_CACHE_MISS);

    // Enum bijection: same raw values across two enum classes, plus negative int64 values.
    const void *enumA = (const void *)(uintptr_t)0xE201;
    const void *enumB = (const void *)(uintptr_t)0xE202;
    UnityCachePutEnumName(&cache, enumA, 0, (void *)"Bronze", true);
    UnityCachePutEnumName(&cache, enumA, -1, (void *)"Invalid", true);
    UnityCachePutEnumName(&cache, enumB, 0, (void *)"Hand", true);

    void *tok = NULL;
    assert(UnityCacheFindEnumName(&cache, enumA, 0, &tok) == UNITY_CACHE_HIT && strcmp((const char *)tok, "Bronze") == 0);
    assert(UnityCacheFindEnumName(&cache, enumA, -1, &tok) == UNITY_CACHE_HIT && strcmp((const char *)tok, "Invalid") == 0);
    assert(UnityCacheFindEnumName(&cache, enumB, 0, &tok) == UNITY_CACHE_HIT && strcmp((const char *)tok, "Hand") == 0);

    UnityCachedEnumValue ev = {.gcHandle = 0x1234, .rawValue = 3, .valueSize = 4};
    UnityCachePutEnumValue(&cache, enumA, "Diamond", &ev, true);
    UnityCachePutEnumValue(&cache, enumA, "Nope", NULL, false);
    UnityCachedEnumValue evGot;
    assert(UnityCacheFindEnumValue(&cache, enumA, "Diamond", &evGot) == UNITY_CACHE_HIT && evGot.gcHandle == 0x1234);
    assert(UnityCacheFindEnumValue(&cache, enumA, "Nope", &evGot) == UNITY_CACHE_MISS);

    UnityRuntimeCacheDestroy(&cache);
}

static void TestGameFrameSingleLoopArbitration(void) {
    GameFrameScheduler s;
    GameFrameSchedulerInit(&s);

    // Before canvas is hooked, fallback timer runs and emits low-freq ticks.
    GameFrameTickPlan p = GameFrameScheduleTick(&s, 1.00, false, false);
    assert(p.shouldRun && p.isLowFreq && p.isFallback);

    // Once canvas is hooked and ticking at 60 Hz, fallback timer is skipped.
    p = GameFrameScheduleTick(&s, 1.15, true, true);
    assert(p.shouldRun && p.isLowFreq && !p.isFallback);
    p = GameFrameScheduleTick(&s, 1.166, true, true);
    assert(p.shouldRun && !p.isLowFreq && !p.isFallback);
    p = GameFrameScheduleTick(&s, 1.20, false, true);
    assert(!p.shouldRun && p.isFallback);

    // After 0.10s of canvas ticks, low-freq triggers again on canvas.
    p = GameFrameScheduleTick(&s, 1.26, true, true);
    assert(p.shouldRun && p.isLowFreq && !p.isFallback);

    // While canvas stalled < 0.20s, fallback still skips; at >= 0.20s, fallback timer takes over cleanly.
    p = GameFrameScheduleTick(&s, 1.45, false, true);
    assert(!p.shouldRun && p.isFallback);
    p = GameFrameScheduleTick(&s, 1.47, false, true);
    assert(p.shouldRun && p.isLowFreq && p.isFallback);
}

static void TestTransitionBackoffAndResets(void) {
    GameFrameScheduler s;
    GameFrameSchedulerInit(&s);
    uint64_t gameScene = GameFrameHashCString("GameScene");
    uintptr_t state1 = 0x1000;

    // Initial scan allowed at t=1.0; missing objects double backoff: 0.5 -> 1.0 -> 2.0 -> 4.0 -> 4.0.
    assert(GameFrameScheduleCanScanTransitions(&s, 1.0, gameScene, state1, false));
    GameFrameScheduleNoteTransitionScan(&s, 1.0, true);
    assert(!GameFrameScheduleCanScanTransitions(&s, 1.4, gameScene, state1, false));
    assert(GameFrameScheduleCanScanTransitions(&s, 1.5, gameScene, state1, false));
    GameFrameScheduleNoteTransitionScan(&s, 1.5, true); // next at 2.5, backoff now 2.0
    assert(!GameFrameScheduleCanScanTransitions(&s, 2.4, gameScene, state1, false));
    assert(GameFrameScheduleCanScanTransitions(&s, 2.5, gameScene, state1, false));
    GameFrameScheduleNoteTransitionScan(&s, 2.5, true); // next at 4.5, backoff now 4.0
    assert(!GameFrameScheduleCanScanTransitions(&s, 4.4, gameScene, state1, false));
    assert(GameFrameScheduleCanScanTransitions(&s, 4.5, gameScene, state1, false));
    GameFrameScheduleNoteTransitionScan(&s, 4.5, true); // next at 8.5, capped at 4.0
    assert(!GameFrameScheduleCanScanTransitions(&s, 8.4, gameScene, state1, false));
    assert(GameFrameScheduleCanScanTransitions(&s, 8.5, gameScene, state1, false));

    // Scene change resets backoff immediately.
    uint64_t loadingScene = GameFrameHashCString("GameplayLoading");
    assert(GameFrameScheduleCanScanTransitions(&s, 8.51, loadingScene, state1, false));
    GameFrameScheduleNoteTransitionScan(&s, 8.51, true);
    assert(!GameFrameScheduleCanScanTransitions(&s, 8.9, loadingScene, state1, false));

    // AppState change resets backoff immediately.
    uintptr_t state2 = 0x2000;
    assert(GameFrameScheduleCanScanTransitions(&s, 8.91, loadingScene, state2, false));
    GameFrameScheduleNoteTransitionScan(&s, 8.91, true);
    assert(!GameFrameScheduleCanScanTransitions(&s, 9.2, loadingScene, state2, false));

    // Static transition rising edge resets backoff immediately.
    assert(GameFrameScheduleCanScanTransitions(&s, 9.21, loadingScene, state2, true));

    // Finding all objects resets backoff back to 0.5s.
    GameFrameScheduleNoteTransitionScan(&s, 9.21, false);
    assert(!GameFrameScheduleCanScanTransitions(&s, 9.6, loadingScene, state2, true));
    assert(GameFrameScheduleCanScanTransitions(&s, 9.72, loadingScene, state2, true));
}

static void TestSettingsVaultSpeedAndPreviewGates(void) {
    GameFrameScheduler s;
    GameFrameSchedulerInit(&s);

    // Settings gating: mounted never scans; with PopupManager, only when isSettingsOpen; without, 5s fallback.
    assert(!GameFrameScheduleShouldScanSettings(&s, 1.0, true, true, true));
    assert(!GameFrameScheduleShouldScanSettings(&s, 1.0, false, true, false));
    assert(GameFrameScheduleShouldScanSettings(&s, 1.0, false, true, true));
    assert(!GameFrameScheduleShouldScanSettings(&s, 1.3, false, true, true));
    assert(GameFrameScheduleShouldScanSettings(&s, 1.5, false, true, true));
    assert(GameFrameScheduleShouldScanSettings(&s, 2.0, false, false, false));
    assert(!GameFrameScheduleShouldScanSettings(&s, 6.9, false, false, false));
    assert(GameFrameScheduleShouldScanSettings(&s, 7.0, false, false, false));

    // Vault gating: immediate on appearing, 0.25s steady, 0.50s miss.
    assert(GameFrameScheduleShouldReadVault(&s, 10.0, true, false));
    assert(!GameFrameScheduleShouldReadVault(&s, 10.2, false, true));
    assert(GameFrameScheduleShouldReadVault(&s, 10.26, false, true));
    assert(!GameFrameScheduleShouldReadVault(&s, 10.45, false, true));
    assert(GameFrameScheduleShouldReadVault(&s, 10.52, false, false));
    assert(!GameFrameScheduleShouldReadVault(&s, 11.00, false, false));
    assert(GameFrameScheduleShouldReadVault(&s, 11.03, false, false));

    // Speed gating: 0.35s subscribed, 0.10s unsubscribed, forceNow immediate.
    assert(GameFrameScheduleShouldEnforceSpeed(&s, 20.0, true, false));
    assert(!GameFrameScheduleShouldEnforceSpeed(&s, 20.30, true, false));
    assert(GameFrameScheduleShouldEnforceSpeed(&s, 20.36, true, false));
    assert(GameFrameScheduleShouldEnforceSpeed(&s, 20.40, true, true));
    assert(!GameFrameScheduleShouldEnforceSpeed(&s, 20.45, false, false));
    assert(GameFrameScheduleShouldEnforceSpeed(&s, 20.76, false, false));
    assert(!GameFrameScheduleShouldEnforceSpeed(&s, 20.80, false, false));
    assert(GameFrameScheduleShouldEnforceSpeed(&s, 20.87, false, false));

    // Encounter inventory gating: skipped in combat/lobby when no tooltip active.
    assert(!GameFrameScheduleShouldRefreshEncounterInventory(&s, 30.0, false, false, 0x1, 0x2));
    assert(GameFrameScheduleShouldRefreshEncounterInventory(&s, 30.0, true, false, 0x1, 0x2));
    assert(!GameFrameScheduleShouldRefreshEncounterInventory(&s, 30.4, true, false, 0x1, 0x2));
    assert(GameFrameScheduleShouldRefreshEncounterInventory(&s, 30.4, true, true, 0x1, 0x2)); // tooltipActive=0.35s
    assert(GameFrameScheduleShouldRefreshEncounterInventory(&s, 30.45, true, false, 0x1, 0x3)); // state change

    // Enchantment prewarm gating.
    assert(!GameFrameScheduleShouldPrewarmEnchantments(false, false, false, false, false));
    assert(GameFrameScheduleShouldPrewarmEnchantments(true, false, false, false, false));
    assert(GameFrameScheduleShouldPrewarmEnchantments(false, true, false, false, false));
    assert(!GameFrameScheduleShouldPrewarmEnchantments(true, true, true, false, false));
    assert(!GameFrameScheduleShouldPrewarmEnchantments(true, true, false, true, false));
    assert(!GameFrameScheduleShouldPrewarmEnchantments(true, true, false, false, true));

    // Single-pass scene object selector.
    void *o1 = (void *)(uintptr_t)0x11;
    void *o2 = (void *)(uintptr_t)0x22;
    void *o3 = (void *)(uintptr_t)0x33;
    UnitySceneCandidate cands1[] = {
        {o1, false, true},
        {o2, true, true},
        {o3, true, true},
    };
    assert(GameFrameSelectSceneObject(cands1, 3) == o2);
    UnitySceneCandidate cands2[] = {
        {o1, false, false},
        {o2, false, true},
        {o3, false, true},
    };
    assert(GameFrameSelectSceneObject(cands2, 3) == o2);
    UnitySceneCandidate cands3[] = {{o1, false, false}};
    assert(GameFrameSelectSceneObject(cands3, 1) == NULL);
    assert(GameFrameSelectSceneObject(NULL, 0) == NULL);
}

static void TestHistoryMenuLifecycle(void) {
    HistoryMenuState state = {0};
    assert(HistoryMenuStep(&state, 0, false, false, false, false) == HistoryMenuHide);
    assert(HistoryMenuStep(&state, 1, true, false, false, false) == HistoryMenuMount);
    // The donor has not been populated yet. Retry with a bounded cadence.
    assert(HistoryMenuStep(&state, 1.01, true, false, false, false) == HistoryMenuHide);
    assert(HistoryMenuStep(&state, 1.5, true, false, false, false) == HistoryMenuMount);
    assert(HistoryMenuStep(&state, 1.6, true, true, true, false) == HistoryMenuShow);
    assert(state.alpha == 0);
    assert(HistoryMenuStep(&state, 1.7, true, true, true, false) == HistoryMenuShow);
    assert(state.alpha > .39 && state.alpha < .41);
    assert(HistoryMenuStep(&state, 1.76, true, true, true, false) == HistoryMenuShow);
    assert(state.alpha > .63 && state.alpha < .65);
    assert(HistoryMenuStep(&state, 1.8, false, true, true, true) == HistoryMenuHide);
    // Closing cuts input at once but fades at the same speed as opening.
    assert(!state.shown && state.alpha > .47 && state.alpha < .49);
    assert(HistoryMenuStep(&state, 1.85, false, true, true, true) == HistoryMenuHide);
    assert(state.alpha > .27 && state.alpha < .29);
    assert(HistoryMenuStep(&state, 1.9, true, true, true, false) == HistoryMenuShow);
    assert(state.alpha > .27 && state.alpha < .29);
    assert(HistoryMenuStep(&state, 2.4, true, true, true, false) == HistoryMenuShow);
    assert(state.alpha == 1);
    // Controller, pool or parent has changed. Never dispatch a click from the old tile.
    assert(HistoryMenuStep(&state, 2.5, false, true, true, false) == HistoryMenuHide);
    assert(state.alpha > .59 && state.alpha < .61);
    assert(HistoryMenuStep(&state, 2.7, false, true, true, false) == HistoryMenuHide);
    assert(state.alpha == 0);
    assert(HistoryMenuStep(&state, 3, true, true, false, true) == HistoryMenuDiscard);
    assert(HistoryMenuStep(&state, 3.1, true, false, false, false) == HistoryMenuMount);
}

static void TestHistoryMenuTap(void) {
    HistoryMenuState state = {0};
    // A selected donor or a click during close must never open a panel.
    assert(HistoryMenuStep(&state, 0, true, true, true, true) == HistoryMenuShow);
    // Keep a quick release visible, including when the next frame no longer reports isOn.
    assert(HistoryMenuStep(&state, .1, true, true, true, true) == HistoryMenuPress);
    assert(HistoryMenuStep(&state, .13, true, true, true, true) == HistoryMenuShow);
    assert(HistoryMenuStep(&state, .18, true, true, true, false) == HistoryMenuOpen);
    assert(HistoryMenuStep(&state, .2, true, true, true, true) == HistoryMenuHide);
    assert(HistoryMenuStep(&state, .3, false, true, true, true) == HistoryMenuHide);
    assert(HistoryMenuStep(&state, .4, true, true, true, false) == HistoryMenuShow);
    assert(HistoryMenuStep(&state, .5, true, true, true, true) == HistoryMenuPress);
    assert(HistoryMenuStep(&state, .52, false, true, true, false) == HistoryMenuHide);
    assert(HistoryMenuStep(&state, .7, true, true, true, false) == HistoryMenuShow);
    assert(HistoryMenuStep(&state, .8, true, true, true, true) == HistoryMenuPress);
    assert(HistoryMenuStep(&state, .82, true, true, false, false) == HistoryMenuDiscard);
    assert(HistoryMenuStep(&state, 1, true, false, false, false) == HistoryMenuMount);
}

static void TestHistoryMenuRebuild(void) {
    HistoryMenuState state = {0};
    unsigned mounts = 0, opens = 0, discards = 0;
    unsigned owner = 0;
    for (unsigned frame = 0; frame < 180; frame++) {
        unsigned instance = frame < 60 ? 1 : frame < 120 ? 2 : 0;
        // First controller cycles closed/open. The second replaces it on a tap.
        bool expanded = instance && (frame < 40 || frame >= 50);
        bool selected = frame == 60 || frame >= 90;
        HistoryMenuAction action = HistoryMenuStep(&state, frame / 60., expanded, owner != 0,
                                                   owner == instance, selected);
        if (action == HistoryMenuMount) {
            assert(!owner);
            owner = instance;
            mounts++;
        } else if (action == HistoryMenuDiscard) {
            assert(owner && owner != instance);
            owner = 0;
            discards++;
        } else if (action == HistoryMenuPress) {
            assert(frame == 90);
        } else if (action == HistoryMenuOpen) {
            assert(frame == 95);
            opens++;
        } else if (!expanded || frame > 95) {
            assert(action == HistoryMenuHide);
        }
    }
    assert(mounts == 2 && discards == 2 && opens == 1 && !owner);
}

static void TestHistoryPaths(void) {
    HistoryAccess access = {.settingsOpen = true};
    assert(HistoryPath(access) == HistoryUnavailable);
    access.fightMenuOpen = access.inRun = true;
    assert(HistoryPath(access) == HistoryUnavailable);
    access.inRun = false;
    access.settingsOpen = false;
    assert(HistoryPath(access) == HistoryUnavailable);
    access.inRun = true;
    assert(HistoryPath(access) == HistoryFightMenu);
    access.playing = true;
    assert(HistoryPath(access) == HistoryUnavailable);
    access.settingsOpen = true;
    assert(HistoryPath(access) == HistoryUnavailable);
    access.playing = false;
    access.blocked = true;
    assert(HistoryPath(access) == HistoryUnavailable);
    access.settingsOpen = false;
    assert(HistoryPath(access) == HistoryUnavailable);
    access.blocked = access.fightMenuOpen = false;
    assert(HistoryPath(access) == HistoryUnavailable);
}

int main(void) {
    TestHistoryPaths();
    TestHistoryMenuRebuild();
    TestHistoryMenuTap();
    TestHistoryMenuLifecycle();
    TestUnityRuntimeCacheClasses();
    TestUnityRuntimeCacheMethodsAndOverloads();
    TestUnityRuntimeCacheFieldsStaticPropsEnums();
    TestGameFrameSingleLoopArbitration();
    TestTransitionBackoffAndResets();
    TestSettingsVaultSpeedAndPreviewGates();
    printf("All native UnityRuntimeCache & GameFrameSchedule tests passed.\n");
    return 0;
}
