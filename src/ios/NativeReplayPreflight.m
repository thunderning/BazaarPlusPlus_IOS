#import "NativeReplayGate.h"
#import "UnityRuntime.h"

static NRFlag Flag(Object *value) {
    if (!UnityIsClass(value,"Boolean")) return NRUnknown;
    const bool *flag=unity.object_unbox(value);
    return !flag ? NRUnknown : *flag ? NRYes : NRNo;
}

static NRFlag ReadFlag(ClassInfo *type,const char *getter) {
    return Flag(UnityStaticGetter(type,getter));
}

static NSString *Text(NRFlag value) {
    return value==NRYes ? @"true" : value==NRNo ? @"false" : @"?";
}

bool NRLobbyName(NSString *name) {
    return [name isEqual:@"HeroSelectScene"] || [name isEqual:@"MainMenuScene"];
}

NRFlag NRSceneLoaded(int scene) {
    ClassInfo *loader=FindClassIn2("","TheBazaar","SceneLoader");
    if (!loader || !unity.class_is_inited(loader)) return NRUnknown;
    return Flag(Call(unity.class_get_method_from_name(loader,"IsSceneLoaded",1),NULL,(void *[]){&scene},NULL));
}

// UnityStaticFieldObject collapses missing metadata and a legitimate null.
// Check the field shape and initialized owner before using the void IL2CPP read.
static BOOL ReadStatic(ClassInfo *owner,const char *name,ClassInfo *type,void *out) {
    if (!owner || !type || !unity.class_is_inited(owner)) return NO;
    FieldInfo *field=unity.class_get_field_from_name(owner,name);
    if (!field || !(unity.field_get_flags(field)&16)) return NO;
    const Type *actual=unity.field_get_type(field);
    if (!actual || unity.class_from_type(actual)!=type) return NO;
    unity.field_static_get_value(field,out);
    return YES;
}

// Resume is diagnostic only. 13334 HasActiveRun dereferences RunConfig + 20.
static NRFlag ResumeFlag(ClassInfo *data) {
    @try {
        Object *config=UnityStaticFieldObject(FindClass("TheBazaar","ClientCache"),"RunConfig");
        if (UnityIsKind(config,FindClass("TheBazaar","RunConfigurationCache")))
            return ReadFlag(data,"get_HasActiveRun");
    } @catch (NSException *e) { (void)e; }
    return NRUnknown;
}

static BOOL ReadLive(NRPlayFacts *facts,NSString **snapshot) {
    ClassInfo *app=FindClass("TheBazaar","AppState");
    ClassInfo *data=FindClass("TheBazaar","Data");
    ClassInfo *loader=FindClassIn2("","TheBazaar","SceneLoader");
    if (!app || !data || !loader) return NO;
    facts->runtime=true;
    facts->transition=ReadFlag(loader,"get_IsTransitioning");
    Object *active=UnityStaticGetter(loader,"get_ActiveScene");
    NSString *scene=UnityIsKind(active,FindClass("TheBazaar","SceneID")) ? UnityEnumName(active) : nil;
    facts->menu=NRLobbyName(scene) && NRSceneLoaded(NRLobbyScene)==NRYes &&
        NRSceneLoaded(NRGameScene)==NRNo && NRSceneLoaded(NRGameplayLoading)==NRNo;
    facts->combat=ReadFlag(data,"get_IsInCombat");
    // The getter runs the normal class constructor if needed. Its success
    // bit distinguishes an unset CurrentState from an invocation failure.
    BOOL read=NO;
    Object *state=Call(unity.class_get_method_from_name(app,"get_CurrentState",0),NULL,NULL,&read);
    // field_static_get_value has no status. Reject a destination left untouched.
    Object *unwritten=(Object *)&read;
    Object *handler=unwritten;
    ClassInfo *handlerType=FindClass("TheBazaar","GameSimHandler");
    NRFlag present=NRUnknown,initialized=NRUnknown;
    if (ReadStatic(app,"_gameSimHandler",handlerType,&handler) && handler!=unwritten) {
        BOOL syncing=NO;
        if (!handler) {
            present=NRNo;
            facts->sync=ReadFlag(app,"get_IsSyncingRun");
        } else if (UnityIsKind(handler,handlerType)) {
            present=NRYes;
            if (UnityFieldBool(handler,"<IsHandlingRunSync>k__BackingField",&syncing))
                facts->sync=syncing ? NRYes : ReadFlag(app,"get_IsSyncingRun");
        }
    }
    facts->waiting=ReadFlag(app,"get_IsWaitingForServerResponse");
    if (read && !state) {
        uint8_t ready=2;
        if (ReadStatic(app,"_isInitialized",FindClass("System","Boolean"),&ready) && ready<=1)
            initialized=ready ? NRYes : NRNo;
    }
    facts->emptyState=read && NRIdleState(UnityIsKind(state,FindClass("TheBazaar","EmptyState")),
                                          !state,present,initialized);
    facts->replay=UnityIsKind(state,FindClass("TheBazaar","ReplayState"));
    facts->inRun=UnityIsKind(state,FindClass("TheBazaar","StartTournamentSpectateAppState")) ||
                 UnityIsKind(state,FindClass("TheBazaar","RunAppState")) ||
                 UnityIsKind(state,FindClass("TheBazaar","StartRunAppState"));
    if (snapshot) {
        facts->resume=ResumeFlag(data);
        NSString *stateName=read ? @"null" : @"?";
        if (read && state) {
            const char *name=unity.class_get_name(unity.object_get_class(state));
            stateName=name ? [NSString stringWithUTF8String:name] : @"?";
        }
        *snapshot=[NSString stringWithFormat:@"scene=%@ state=%@ trans=%@ run=%@ hdl=%@ sync=%@ wait=%@",
            scene ?: @"?",stateName ?: @"?",Text(facts->transition),Text(facts->resume),
            Text(present),Text(facts->sync),Text(facts->waiting)];
    }
    return YES;
}

NRDenial NRCheckLobby(NRPlayFacts facts,NSString **snapshot) {
    @try {
        facts.runtime=false;
        NRDenial frame=NRPlayRejection(facts);
        if (!facts.supported || !facts.validRow || facts.busy || !facts.fresh ||
            !BindUnity() || !unity.thread_current()) return frame;
        if (!ReadLive(&facts,snapshot)) return frame;
        if (frame!=NRUnavailable) return frame;
        return NRPlayRejection(facts);
    } @catch (NSException *e) { (void)e; return NRException; }
}

bool NRLiveLobby(void) {
    NRPlayFacts f={0};
    return ReadLive(&f,NULL) && f.menu && f.emptyState && f.transition==NRNo &&
        f.combat==NRNo && f.sync==NRNo && f.waiting==NRNo;
}
