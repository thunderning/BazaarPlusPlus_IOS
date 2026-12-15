#import "NativeReplayGate.h"
#import "UnityRuntime.h"

static NRFlag ReadFlag(ClassInfo *type,const char *getter) {
    Object *value=UnityStaticGetter(type,getter);
    if (!UnityIsClass(value,"Boolean")) return NRUnknown;
    const bool *flag=unity.object_unbox(value);
    return !flag ? NRUnknown : *flag ? NRYes : NRNo;
}

NRDenial NRCheckLobby(NRPlayFacts facts) {
    @try {
        facts.runtime=false;
        NRDenial frame=NRPlayRejection(facts);
        if (frame!=NRUnavailable || !BindUnity() || !unity.thread_current()) return frame;
        ClassInfo *app=FindClass("TheBazaar","AppState");
        ClassInfo *data=FindClass("TheBazaar","Data");
        ClassInfo *loader=FindClassIn2("","TheBazaar","SceneLoader");
        if (!app || !data || !loader) return NRUnavailable;
        facts.runtime=true;
        facts.transition=ReadFlag(loader,"get_IsTransitioning");
        if (facts.transition!=NRNo) return NRPlayRejection(facts);
        if (![UnityEnumName(UnityStaticGetter(loader,"get_ActiveScene")) isEqual:@"MainMenuScene"])
            return NRNotMenu;
        facts.combat=ReadFlag(data,"get_IsInCombat");
        // HasActiveRun dereferences ClientCache.RunConfig. IsSyncingRun returns
        // false for a missing handler, which cannot establish an idle lobby.
        Object *config=UnityStaticFieldObject(FindClass("TheBazaar","ClientCache"),"RunConfig");
        if (UnityIsKind(config,FindClass("TheBazaar","RunConfigurationCache")))
            facts.resume=ReadFlag(data,"get_HasActiveRun");
        Object *handler=UnityStaticFieldObject(app,"_gameSimHandler");
        BOOL syncing=NO;
        if (UnityIsKind(handler,FindClass("TheBazaar","GameSimHandler")) &&
            UnityFieldBool(handler,"<IsHandlingRunSync>k__BackingField",&syncing)) {
            facts.sync=ReadFlag(app,"get_IsSyncingRun");
            if (syncing) facts.sync=NRYes;
        }
        facts.waiting=ReadFlag(app,"get_IsWaitingForServerResponse");
        Object *state=UnityStaticGetter(app,"get_CurrentState");
        facts.emptyState=UnityIsKind(state,FindClass("TheBazaar","EmptyState"));
        facts.replay=UnityIsKind(state,FindClass("TheBazaar","ReplayState"));
        facts.inRun=UnityIsKind(state,FindClass("TheBazaar","RunAppState")) ||
                    UnityIsKind(state,FindClass("TheBazaar","StartRunAppState"));
        return NRPlayRejection(facts);
    } @catch (NSException *e) { (void)e; return NRException; }
}
