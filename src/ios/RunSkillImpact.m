#import "RunSkillImpact.h"
#import "RunMessageHooks.h"
#import "RunSkillStore.h"
#import "CoreWebHost.h"
#import "HistoryValues.h"
#import "NativeReplay.h"

// 13629 snapshots expose fields, records expose auto-property backing fields.
// Never invoke an instance getter on a boxed struct.
static Object *Read(Object *object, NSString *key) {
    if (!object) return NULL;
    Object *v = UnityFieldObject(object, key.UTF8String);
    if (!v) v = UnityFieldObject(object, [NSString stringWithFormat:@"<%@>k__BackingField",key].UTF8String);
    if (v && !strcmp(unity.class_get_name(unity.object_get_class(v)), "Nullable`1")) {
        BOOL present = NO;
        return UnityFieldBool(v, "hasValue", &present) && present ? UnityFieldObject(v, "value") : NULL;
    }
    return v;
}

static id Scalar(Object *v) {
    if (!v) return nil;
    NSString *text = UnityManagedString(v) ?: BPPHistoryInstance(v) ?: UnityEnumName(v);
    if (text) return text;
    if (UnityIsClass(v,"Boolean")) return @(UnityUnboxBool(v));
    if (UnityIsClass(v,"Guid")) {
        const MethodInfo *m = Method(unity.object_get_class(v), "ToString", 0);
        return UnityManagedString(Call(m, unity.object_unbox(v), NULL, NULL));
    }
    if (UnityIsClass(v,"Byte")) return @(*(uint8_t *)unity.object_unbox(v));
    if (UnityIsClass(v,"UInt16")) return @(*(uint16_t *)unity.object_unbox(v));
    return UnityBoxedInt(v);
}

static void CopyFields(NSMutableDictionary *out, Object *object, NSArray *keys) {
    for (NSString *key in keys) out[key] = Scalar(Read(object,key));
}

static Object *InterfaceCall(Object *obj, ClassInfo *type, const char *name) {
    if (!obj || !UnityIsKind(obj,type)) return NULL;
    const MethodInfo *m = Method(type,name,0);
    m = m ? unity.object_get_virtual_method(obj,m) : NULL;
    if (!m) return NULL;
    return Call(m, unity.class_is_valuetype(unity.method_get_class(m)) ? unity.object_unbox(obj) : obj, NULL, NULL);
}

static void Each(Object *collection, void (^visit)(Object *)) {
    if (!collection) return;
    Object *it = InterfaceCall(collection,FindClass("System.Collections","IEnumerable"),"GetEnumerator");
    ClassInfo *base = FindClass("System.Collections","IEnumerator");
    while (UnityUnboxBool(InterfaceCall(it,base,"MoveNext"))) {
        Object *obj = InterfaceCall(it,base,"get_Current");
        if (obj) visit(obj);
    }
    InterfaceCall(it,FindClass("System","IDisposable"),"Dispose");
}

static NSArray *Values(Object *list) {
    if (!list) return nil;
    NSMutableArray *result = [NSMutableArray array];
    Each(list, ^(Object *v) {
        id value = Scalar(v);
        if (value) [result addObject:value];
    });
    return result;
}

static NSDictionary *Attributes(Object *model) {
    NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
    Each(Read(model,@"Attributes"), ^(Object *entry) {
        NSString *key = Scalar(UnityFieldObject(entry,"key"));
        if (key) attrs[key] = Scalar(UnityFieldObject(entry,"value"));
    });
    return attrs;
}

// Empty object means the local player. Drop opponent targets entirely.
static NSDictionary *Target(Object *target) {
    if (!target) return nil;
    const char *name = unity.class_get_name(unity.object_get_class(target));
    id value = Scalar(Read(target,@"Target"));
    if (!strcmp(name,"EffectTargetPlayer") && [value isEqual:@"Player"]) return @{};
    if (!strcmp(name,"EffectTargetCard") && value) return @{@"InstanceId":value};
    return nil;
}

static NSArray *Events(Object *model) {
    NSMutableArray *result = [NSMutableArray array];
    Each(Read(model,@"Events"), ^(Object *event) {
        NSString *name = @(unity.class_get_name(unity.object_get_class(event)));
        NSString *prefix = [name hasPrefix:@"CombatSimEvent"] ? @"CombatSimEvent" : @"GameSimEvent";
        if (![name hasPrefix:prefix]) return;
        NSString *kind = [name substringFromIndex:prefix.length];
        static NSDictionary *fields;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            fields = @{
                @"CardSpawned":@[@"InstanceId",@"TemplateId",@"Type",@"CombatantId",@"Section"],
                @"CardDealt":@[@"InstanceId",@"TemplateId",@"Type"],
                @"CardPurchased":@[@"InstanceId",@"BuyPrice",@"CombatantId",@"Section"],
                @"CardSold":@[@"InstanceId",@"SellPrice"],
                @"CardFused":@[@"SelectedInstanceId",@"FusedInstanceId",@"NewTier"],
                @"CardUpgraded":@[@"InstanceId",@"NewTier"],
                @"CardMoved":@[@"InstanceId",@"Owner",@"ToInventory"],
                @"CardDisposed":@[@"InstanceId"], @"PlayerSkillEquipped":@[@"InstanceId",@"Owner"],
                @"PlayerIncomeGained":@[@"Amount"], @"RunDayChanged":@[@"NewDay"],
                @"RunHourChanged":@[@"NewHour"], @"RunRerollCostChanged":@[@"NewCost"],
                @"StateTransitioned":@[@"ToState",@"CurrentEncounterId"],
                @"EffectExecuted":@[@"EffectId",@"ActionType",@"Source",@"TriggerSource"],
                @"EffectAuraExecuted":@[@"EffectId",@"Source"]
            };
        });
        if (!fields[kind]) return;
        NSMutableDictionary *row = [NSMutableDictionary dictionaryWithObject:kind forKey:@"Kind"];
        CopyFields(row,event,fields[kind]);
        if (row[@"CombatantId"]) row[@"Owner"] = row[@"CombatantId"];
        if (row[@"ToInventory"]) row[@"Section"] = row[@"ToInventory"];
        if ([kind isEqual:@"EffectExecuted"]) {
            NSDictionary *target = Target(Read(event,@"Target"));
            row[@"TargetIsPlayer"] = @(target && !target.count);
            row[@"TargetCard"] = target[@"InstanceId"];
        } else if ([kind isEqual:@"EffectAuraExecuted"]) {
            for (NSString *key in @[@"AppliedTo",@"RemovedFrom"]) {
                NSMutableArray *targets = [NSMutableArray array];
                Each(Read(event,key), ^(Object *v) {
                    NSDictionary *target = Target(v);
                    if (target) [targets addObject:target];
                });
                row[key] = targets;
            }
        }
        [result addObject:row];
    });
    return result;
}

static NSArray *Cards(Object *model, BOOL sync) {
    NSMutableArray *cards = [NSMutableArray array];
    Each(Read(model,@"Cards"), ^(Object *entry) {
        Object *card = sync ? entry : UnityFieldObject(entry,"value");
        if (!card) return;
        NSMutableDictionary *row = [NSMutableDictionary dictionary];
        CopyFields(row,card,@[@"InstanceId",@"Tier",@"Size"]);
        if (sync) {
            CopyFields(row,card,@[@"TemplateId",@"Type",@"Owner",@"Section"]);
            row[@"Attributes"] = Attributes(card);
        } else {
            if (![row[@"InstanceId"] length]) row[@"InstanceId"] = Scalar(UnityFieldObject(entry,"key"));
            Object *placement = Read(card,@"Placement");
            CopyFields(row,placement,@[@"Owner",@"Section"]);
            if (placement && !row[@"Section"]) row[@"Section"] = @"None";
            NSMutableArray *changes = [NSMutableArray array];
            Each(Read(card,@"Attributes"), ^(Object *pair) {
                NSMutableDictionary *delta = [NSMutableDictionary dictionary];
                delta[@"Name"] = Scalar(UnityFieldObject(pair,"key"));
                CopyFields(delta,UnityFieldObject(pair,"value"),@[@"DeltaType",@"Value"]);
                if (delta[@"Name"]) [changes addObject:delta];
            });
            if (changes.count) row[@"Attributes"] = changes;
        }
        for (NSString *key in @[@"Tags",@"HiddenTags"]) row[key] = Values(Read(card,key));
        if (row[@"InstanceId"]) [cards addObject:row];
    });
    return cards;
}

static NSDictionary *Project(BPPRunMessage kind, Object *message) {
    Object *data = Read(message,@"Data");
    if (!data) return nil;
    NSMutableDictionary *input = [NSMutableDictionary dictionary];
    input[@"MessageId"] = Scalar(Read(message,@"MessageId"));
    if (kind == BPPCombatSim) {
        input[@"Kind"] = @"combat";
        input[@"Winner"] = Scalar(Read(data,@"Winner"));
        NSMutableArray *frames = [NSMutableArray array];
        Each(Read(data,@"Frames"), ^(Object *frame) {
            NSMutableArray *updates = [NSMutableArray array];
            Each(Read(Read(frame,@"PlayerUpdates"),@"Attributes"), ^(Object *pair) {
                NSMutableDictionary *u = [NSMutableDictionary dictionary];
                CopyFields(u,UnityFieldObject(pair,"value"),@[@"AttributeType",@"PreviousValue",@"CurrentValue"]);
                if (u.count == 3) [updates addObject:u];
            });
            NSArray *events = Events(frame);
            if (events.count || updates.count) [frames addObject:@{@"Events":events,@"Updates":updates}];
        });
        input[@"Frames"] = frames;
    } else {
        BOOL sync = kind == BPPStateSync;
        input[@"Kind"] = sync ? @"sync" : @"sim";
        if (sync) CopyFields(input,Read(data,@"Run"),@[@"Day",@"Hour",@"GameModeId"]);
        else input[@"Events"] = Events(data);
        Object *state = Read(data,@"CurrentState");
        CopyFields(input,state,@[@"StateName",@"CurrentEncounterId",@"RerollsRemaining",@"RerollCost"]);
        input[@"SelectionSet"] = Values(Read(state,@"SelectionSet"));
        Object *rules = Read(state,@"SelectionContextRules");
        input[@"SelectionIsFree"] = Scalar(Read(rules,@"SelectionIsFree"));
        Object *reroll = Read(rules,@"RerollRules");
        if (reroll) {
            NSMutableDictionary *costs = [NSMutableDictionary dictionary];
            CopyFields(costs,reroll,@[@"TotalAllowedRerolls",@"CostIncrease",@"StartingCost",@"CostMax"]);
            input[@"RerollRules"] = costs;
        }
        input[@"Cards"] = Cards(data,sync);
        input[@"PlayerAttributes"] = Attributes(Read(data,@"Player"));
    }
    return input;
}

// Main queue owns the session. Only acknowledged messages leave the FIFO.
// A reset invalidates outstanding completions and replays the unacknowledged head.
static NSMutableArray *pending;
static NSString *path, *unsaved;
static NSDictionary *lines;
static BOOL busy, ready;
static NSUInteger generation;
static double retry;

static void ResetBridge(void) {
    generation++;
    ready = busy = NO;
    retry = 0;
}

static void Pump(void) {
    if (!path || busy || (ready && !pending.count) || CACurrentMediaTime() < retry) return;
    WKWebView *web = CoreWebHost.sharedHost.encounterWebView;
    if (!web) return;
    BOOL begin = !ready;
    NSUInteger token = generation;
    busy = YES;
    NSString *script = begin ? @"return await globalThis.beginRunSkillImpact(payload)" :
                               @"return await globalThis.observeRunSkillImpact(payload)";
    id payload = begin ? (unsaved ?: BPPLoadSkills(path) ?: @"") : pending.firstObject;
    [web callAsyncJavaScript:script arguments:@{@"payload":payload} inFrame:nil inContentWorld:WKContentWorld.pageWorld
        completionHandler:^(id value, NSError *error) {
            if (token != generation) return;
            busy = NO;
            if (web != CoreWebHost.sharedHost.encounterWebView) { ResetBridge(); return; }
            NSDictionary *result = [value isKindOfClass:NSDictionary.class] ? value : nil;
            NSString *json = result[@"stateJson"];
            if (error || ![json isKindOfClass:NSString.class] || ![result[@"lines"] isKindOfClass:NSDictionary.class]) {
                ready = NO;
                retry = CACurrentMediaTime() + 1;
                BPPDebugLog(@"skills",@"bridge=retry");
                return;
            }
            lines = result[@"lines"];
            ready = YES;
            if (!begin) {
                [pending removeObjectAtIndex:0];
                unsaved = BPPSaveSkills(path,json) ? nil : json;
                if (BPPDebugLogIsEnabled()) BPPDebugLog(@"skills",[NSString stringWithFormat:@"lines=%lu queued=%lu saved=%d",
                    (unsigned long)lines.count,(unsigned long)pending.count,!unsaved]);
            }
            Pump();
        }];
}

static void Accept(NSString *run, NSDictionary *input) {
    if (run.length) {
        NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,NSUserDomainMask,YES).firstObject;
        NSString *next = BPPSkillPath([base stringByAppendingPathComponent:@"BazaarPlusPlus/run-skill-impact"],run);
        if (![next isEqual:path]) {
            if (path) [pending removeAllObjects];
            ResetBridge();
            lines = nil;
            unsaved = nil;
            path = next;
            if (!BPPLoadSkills(path)) BPPPruneSkills(path);
        }
    } else if (input) {
        if (pending.count >= 256) {
            [pending removeObjectAtIndex:busy && ready ? 1 : 0];
            BPPDebugLog(@"skills",@"queue=overflow");
        }
        [pending addObject:input];
    }
    Pump();
}

static void Observe(BPPRunMessage kind, Object *message) {
    NSString *run = kind == BPPInitialized ? UnityManagedString(Read(message,@"RunId")) : nil;
    if (run.length) BPPDebugLog(@"skills", @"run=init");
    NSDictionary *input = kind == BPPInitialized ? nil : Project(kind,message);
    if (NSThread.isMainThread) Accept(run,input);
    else dispatch_async(dispatch_get_main_queue(), ^{ Accept(run,input); });
}

void BPPInstallRunSkills(void) {
    if (!pending) {
        pending = [NSMutableArray array];
        BPPSubscribeRunMessages(Observe);
        [NSNotificationCenter.defaultCenter addObserverForName:BPPWebHostDidResetNotification object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { ResetBridge(); }];
    }
    BPPInstallRunMessageHooks();
}

static NSString *CachedRunID(void) {
    ClassInfo *app = FindClass("TheBazaar","AppState");
    ClassInfo *expected = FindClass("BazaarGameShared.Infra.Messages","NetMessageRunInitialized");
    if (!app || !unity.class_is_inited(app) || !expected || unity.class_is_valuetype(expected)) return nil;
    FieldInfo *field = unity.class_get_field_from_name(app,"_cachedRunInitialized");
    if (!field || !(unity.field_get_flags(field) & 0x10)) return nil;
    const Type *type = unity.field_get_type(field);
    if (!type || unity.class_from_type(type) != expected) return nil;
    Object *cached = NULL;
    unity.field_static_get_value(field,&cached);
    if (!cached || unity.object_get_class(cached) != expected) return nil;
    NSString *run = UnityManagedString(UnityFieldObject(cached,"<RunId>k__BackingField"));

    // A stale initialization can survive a return to the lobby. Reject a known mismatch.
    ClassInfo *manager = FindClass("Networking","NetworkManager");
    Object *network = manager && unity.class_is_inited(manager) ? UnityStaticGetter(manager,"GetInstance") : NULL;
    Object *identifier = UnityIsKind(network,manager) ? UnityFieldObject(network,"_runId") : NULL;
    NSString *current = UnityManagedString(UnityFieldObject(identifier,"_value"));
    return BPPSkillResumeID(run,current);
}

void BPPRunSkillTick(GameFrameSnapshot *snapshot) {
    if (NativeReplayPlaybackActive()) return;
    if (snapshot.endOfRun && !snapshot.isReplay) {
        if (path) {
            ResetBridge();
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            [CoreWebHost.sharedHost.encounterWebView callAsyncJavaScript:@"return await globalThis.endRunSkillImpact()"
                arguments:@{} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
            path = unsaved = nil;
            lines = nil;
        }
        [pending removeAllObjects];
        return;
    }
    if (unsaved && snapshot.isLowFreq && BPPSaveSkills(path,unsaved)) unsaved = nil;
    if (snapshot.inGameScene && (snapshot.role || snapshot.clockInRun)) {
        if (!path && snapshot.run && !snapshot.isReplay && !snapshot.changing && snapshot.isLowFreq) {
            NSString *run = CachedRunID();
            if (run) {
                BPPDebugLog(@"skills", @"run=resume");
                Accept(run,nil); // No previous path, so early messages stay in FIFO order.
            }
        }
        Pump();
    }
}

NSString *BPPRunSkillLine(NSString *instance) {
    return instance.length ? lines[instance] : nil;
}
