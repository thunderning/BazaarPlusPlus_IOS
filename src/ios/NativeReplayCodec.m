#import "NativeReplayCodec.h"
#import "NativeReplayStore.h"
#ifdef __APPLE__
#import <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

#define CLS(ns,n) FindClass(ns,n)
#define SYS(n) CLS("System",n)
#define GAME(n) CLS("TheBazaar",n)
#define MSG(n) CLS("BazaarGameShared.Infra.Messages",n)
#define MP(n) CLS("MessagePack",n)
#define FIELD(o,n) UnityFieldObject(o,n)
static const char *slots[]={"SpawnMessage","CombatMessage","DespawnMessage"};
static ClassInfo *Message(int i) { return i==1 ? MSG("NetMessageCombatSim") : MSG("NetMessageGameSim"); }
static BOOL Is(Object *o,ClassInfo *c) { return o && c && unity.object_get_class(o)==c; }
static double Now(void) { return NSProcessInfo.processInfo.systemUptime; }

Object *NRBoardSim(Object *board, BOOL *known) {
    *known=NO;
    ClassInfo *owner=FindClass("","BoardManager");
    ClassInfo *simType=FindClass("BazaarGameShared.Infra.Messages.CombatSimEvents","CombatSim");
    if (!Is(board,owner) || !simType || unity.class_is_valuetype(simType)) return NULL;
    FieldInfo *field=unity.class_get_field_from_name(owner,"_lastCombatSim");
    if (!field || (unity.field_get_flags(field)&0x50) ||
        unity.field_get_offset(field)<2*sizeof(void *)) return NULL;
    const Type *type=unity.field_get_type(field);
    if (!type || unity.class_from_type(type)!=simType) return NULL;
    Object *sim=FIELD(board,"_lastCombatSim");
    *known=!sim || Is(sim,simType);
    return *known ? sim : NULL;
}

// Select the non-generic Type overloads by every parameter and the return type.
// No direct managed function pointers, writer structs or inferred field offsets.
static const MethodInfo *Exact(ClassInfo *owner,const char *name,BOOL isStatic,
                               ClassInfo *result,int count,ClassInfo **args) {
    if (!owner || !result) return NULL;
    void *it=NULL;
    const MethodInfo *m;
    while ((m=unity.class_get_methods(owner,&it))) {
        if (strcmp(unity.method_get_name(m),name) || unity.method_get_param_count(m)!=(unsigned)count ||
            !!(unity.method_get_flags(m,NULL)&16)!=isStatic ||
            unity.class_from_type(unity.method_get_return_type(m))!=result) continue;
        int i=0;
        while (i<count && args[i] && unity.class_from_type(unity.method_get_param(m,i))==args[i]) i++;
        if (i==count) return m;
    }
    return NULL;
}

Object *NRLatest(void) {
    ClassInfo *manager=CLS("Networking","NetworkManager");
    if (!manager || !unity.class_is_inited(manager)) return NULL;
    Object *instance=Call(Exact(manager,"GetInstance",YES,manager,0,NULL),NULL,NULL,NULL);
    Object *processor=Is(instance,manager) ? FIELD(instance,"_netMessageProcessor") : NULL;
    return Is(processor,GAME("NetMessageProcessor")) ? FIELD(processor,"<LastCombatSequence>k__BackingField") : NULL;
}

Object *NRCombat(Object *seq) {
    if (!Is(seq,GAME("CombatSequenceMessages"))) return NULL;
    for (int i=0;i<3;i++) if (!Is(FIELD(seq,slots[i]),Message(i))) return NULL;
    return FIELD(FIELD(seq,slots[1]),"<Data>k__BackingField");
}

typedef struct {
    const MethodInfo *write,*read,*streamCtor,*sequenceCtor;
    Object *options,*none;
    ClassInfo *stream,*bytes;
} Codec;

// 13334 only. M60683 derives Options from Standard with compression 2 and
// minimum length 1024. M29516 reaches the same class initializer as the native
// export, but runtime_invoke gives Call an exception channel. Never invoke the
// .cctor directly, initialize other game classes or relax UnityRuntime's guard.
static BOOL PrepareConfig(ClassInfo *config,BOOL *ran) {
    *ran=NO;
    ClassInfo *runtime=SYS("RuntimeType"), *handle=SYS("RuntimeTypeHandle");
    ClassInfo *helpers=CLS("System.Runtime.CompilerServices","RuntimeHelpers");
    if (!handle || !unity.class_is_valuetype(handle)) return NO;
    const MethodInfo *getter=Exact(runtime,"get_TypeHandle",NO,handle,0,NULL);
    const MethodInfo *init=Exact(helpers,"RunClassConstructor",YES,SYS("Void"),1,&handle);
    if (!getter || !init) return NO;
    const Type *type=unity.class_get_type(config);
    Object *reflected=type ? unity.type_get_object(type) : NULL;
    if (!Is(reflected,runtime)) return NO;
    Object *boxed=Call(getter,reflected,NULL,NULL);
    if (!Is(boxed,handle)) return NO;
    void *arg=unity.object_unbox(boxed);
    if (!arg) return NO;
    BOOL ok=NO;
    *ran=YES; // The helper was invoked. It can return without executing .cctor.
    Call(init,NULL,(void *[]){arg},&ok);
    return ok;
}

static BOOL Resolve(Codec *c,NSString **why) {
    ClassInfo *config=CLS("BazaarGameShared","MessagePackConfig");
    if (!config) { *why=@"缺少 MessagePackConfig 类"; return NO; }
    ClassInfo *opts=MP("MessagePackSerializerOptions"), *token=CLS("System.Threading","CancellationToken");
    if (!opts) { *why=@"缺少 MessagePackSerializerOptions 类"; return NO; }
    if (!token) { *why=@"缺少 CancellationToken 类型"; return NO; }
    // Metadata readiness does not establish that the static field was populated.
    c->options=UnityStaticFieldObject(config,"Options");
    if (!c->options) {
        BOOL ran=NO;
        BOOL ok=PrepareConfig(config,&ran);
        if (ok) c->options=UnityStaticFieldObject(config,"Options");
        if (!c->options) {
            NSString *reason=!ran ? @"MessagePackConfig 初始化入口不可用" :
                !ok ? @"MessagePackConfig 初始化失败" : @"MessagePackConfig.Options 为空或不可读";
            *why=[NSString stringWithFormat:@"%@ (inited=%d ran=%d ok=%d，ran 仅指调用入口)",
                reason,unity.class_is_inited(config),ran,ok];
            return NO;
        }
    }
    if (!UnityIsKind(c->options,opts)) { *why=@"MessagePackConfig.Options 类型不符"; return NO; }
    // M25275 is a static value getter, independent of guarded static field reads.
    *why=@"CancellationToken.None 不可用";
    if (!unity.class_is_valuetype(token)) return NO;
    c->none=Call(Exact(token,"get_None",YES,token,0,NULL),NULL,NULL,NULL);
    if (!Is(c->none,token)) return NO;
    *why=@"13334 序列化签名 M130208 / M130212 或构造器不匹配";
    if (!SYS("Byte")) return NO;
    Object *array=unity.array_new(SYS("Byte"),0);
    if (!array) return NO;
    c->bytes=unity.object_get_class(array);
    c->stream=CLS("System.IO","MemoryStream");
    ClassInfo *serializer=MP("MessagePackSerializer");
    c->write=Exact(serializer,"Serialize",YES,c->bytes,4,(ClassInfo *[]){SYS("Type"),SYS("Object"),opts,token});
    c->read=Exact(serializer,"Deserialize",YES,SYS("Object"),4,(ClassInfo *[]){SYS("Type"),CLS("System.IO","Stream"),opts,token});
    c->streamCtor=Exact(c->stream,".ctor",NO,SYS("Void"),1,&c->bytes);
    c->sequenceCtor=Exact(GAME("CombatSequenceMessages"),".ctor",NO,SYS("Void"),3,
                          (ClassInfo *[]){Message(0),Message(2),Message(1)});
    return c->write && c->read && c->streamCtor && c->sequenceCtor;
}

static Object *Construct(ClassInfo *type,const MethodInfo *ctor,void **args) {
    if (!type || unity.class_is_valuetype(type)) return NULL;
    Object *o=unity.object_new(type);
    BOOL ok=NO;
    if (o) Call(ctor,o,args,&ok);
    return ok ? o : NULL;
}

static NSData *Encode(Codec *c,Object *message) {
    Object *type=unity.type_get_object(unity.class_get_type(unity.object_get_class(message)));
    if (!type) return nil;
    Object *a=Call(c->write,NULL,(void *[]){type,message,c->options,unity.object_unbox(c->none)},NULL);
    if (!Is(a,c->bytes)) return nil;
    uint32_t n=unity.array_length(a);
    if (!n || n>NRLimit) return nil;
    return [NSData dataWithBytes:(uint8_t *)a+unity.array_object_header_size() length:n];
}

static Object *Decode(Codec *c,NSData *data,int i) {
    Object *a=unity.array_new(SYS("Byte"),data.length);
    if (!Is(a,c->bytes) || unity.array_length(a)!=data.length) return NULL;
    memcpy((uint8_t *)a+unity.array_object_header_size(),data.bytes,data.length);
    Object *stream=Construct(c->stream,c->streamCtor,(void *[]){a});
    Object *type=unity.type_get_object(unity.class_get_type(Message(i)));
    if (!stream || !type) return NULL;
    Object *message=Call(c->read,NULL,(void *[]){type,stream,c->options,unity.object_unbox(c->none)},NULL);
    return Is(message,Message(i)) ? message : NULL;
}

static int Count(Object *o) {
    if (!o) return -1; // null is distinct from an empty delta
    ClassInfo *k=unity.object_get_class(o);
    if (unity.class_get_rank(k)==1) return (int)unity.array_length(o);
    int32_t n;
    if (UnityFieldInt32(o,"_size",&n)) {
        Object *items=FIELD(o,"_items");
        return n>=0 && n<=100000 && items && unity.class_get_rank(unity.object_get_class(items))==1 &&
            (unsigned)n<=unity.array_length(items) ? n : -2;
    }
    if (UnityFieldInt32(o,"_count",&n)) {
        int32_t freeCount;
        Object *entries=FIELD(o,"_entries");
        if (UnityFieldInt32(o,"_freeCount",&freeCount)) {
            if (n<0 || n>100000 || freeCount<0 || freeCount>n ||
                (n && (!entries || unity.class_get_rank(unity.object_get_class(entries))!=1 ||
                       (unsigned)n>unity.array_length(entries)))) return -2;
            return n-freeCount;
        }
    }
    if (unity.class_is_valuetype(k)) return -2;
    return UnityUnboxInt32(Get(o,"get_Count"),&n) && n>=0 && n<=100000 ? n : -2;
}

static Object **Items(Object *list,int n,ClassInfo *type) {
    Object *a=FIELD(list,"_items");
    ClassInfo *k=a ? unity.object_get_class(a) : NULL;
    if (!k || !type || unity.class_get_rank(k)!=1 || unity.class_get_element_class(k)!=type ||
        unity.class_is_valuetype(type) || (unsigned)n>unity.array_length(a)) return NULL;
    return (Object **)((uint8_t *)a+unity.array_object_header_size());
}

static NSDictionary *Summary(Object *seq,double deadline,NSString **why) {
    *why=@"战斗胜负或帧集合无效";
    Object *sim=NRCombat(seq);
    const char *ns="BazaarGameShared.Infra.Messages.CombatSimEvents";
    if (!Is(sim,CLS(ns,"CombatSim"))) return nil;
    int32_t win,lose;
    if (!UnityReadInt32(FIELD(sim,"Winner"),&win) || !UnityReadInt32(FIELD(sim,"Loser"),&lose) ||
        (win!=0 && win!=1) || lose!=1-win) return nil;
    Object *list=FIELD(sim,"Frames");
    int frames=Count(list);
    if (frames<=0 || frames>10000) return nil;
    ClassInfo *ft=CLS(ns,"CombatSimFrame");
    Object **items=Items(list,frames,ft);
    if (!items) return nil;
    int events=0, cards=0, updates[2]={0};
    NSMutableData *shape=[NSMutableData dataWithCapacity:frames*6*sizeof(int)];
    ClassInfo *eventType=CLS(ns,"ICombatSimEvent");
    ClassInfo *playerType=CLS(ns,"CombatSimPlayerUpdate");
    for (int i=0;i<frames;i++) {
        if (!(i%32) && Now()>deadline) { *why=@"帧检查超时"; return nil; }
        Object *f=items[i];
        if (!Is(f,ft)) return nil;
        Object *ev=FIELD(f,"Events");
        int e=Count(ev), u=Count(FIELD(f,"CardUpdates"));
        if (e<0 || u< -1 || events+e>100000) return nil;
        Object **rows=Items(ev,e,eventType);
        if (!rows) return nil;
        for (int k=0;k<e;k++) if (!UnityIsKind(rows[k],eventType)) return nil;
        int counts[6]={e,u};
        events+=MAX(e,0);
        cards+=MAX(u,0);
        for (int j=0;j<2;j++) {
            Object *player=FIELD(f,j ? "OpponentUpdates" : "PlayerUpdates");
            if (player && !Is(player,playerType)) return nil;
            int n=Count(FIELD(player,"Attributes"));
            int health=Count(FIELD(player,"HealthAdjustments"));
            if (n< -1 || health< -1) return nil;
            counts[2+j]=n;
            counts[4+j]=health;
            updates[j]+=MAX(n,0);
        }
        [shape appendBytes:counts length:sizeof counts];
    }
    unsigned char hash[32];
#ifdef __APPLE__
    CC_SHA256(shape.bytes,(CC_LONG)shape.length,hash);
#else
    SHA256(shape.bytes,shape.length,hash);
#endif
    NSMutableDictionary *d=[@{@"帧":@(frames),@"事件":@(events),@"胜方":win ? @"对方" : @"我方",
        @"卡更新":@(cards),@"双方属性更新":@[@(updates[0]),@(updates[1])]} mutableCopy];
    [d setObject:[[NSData dataWithBytes:hash length:sizeof hash] base64EncodedStringWithOptions:0] forKey:@"frameDigest"];
    *why=@"字典或集合不可读";
    for (NSString *key in @[@"CardStats",@"VfxKeys",@"PortraitKeys",@"_vfxMap",@"_portraitMap",@"OpponentHealthThresholdsForGold",@"OpponentHealthThresholdsForXp"]) {
        int n=Count(FIELD(sim,key.UTF8String));
        if (n< -1) return nil;
        [d setObject:@(n) forKey:key];
    }
    ns="BazaarGameShared.Infra.Messages.GameSimEvents";
    for (int i=0;i<=2;i+=2) {
        *why=@"开收场 Data、生成事件或属性集合无效";
        Object *g=FIELD(FIELD(seq,slots[i]),"<Data>k__BackingField");
        if (!Is(g,CLS(ns,"GameSim"))) return nil;
        Object *ev=FIELD(g,"Events");
        int n=Count(ev),spawn=0,skills=0;
        if (n< -1 || n>10000) return nil;
        Object **rows=Items(ev,n,CLS(ns,"IGameSimEvent"));
        if (n>0 && !rows) return nil;
        for (int j=0;j<n;j++) {
            if (!(j%128) && Now()>deadline) { *why=@"生成事件检查超时"; return nil; }
            if (!rows[j]) return nil;
            spawn+=Is(rows[j],CLS(ns,"GameSimEventCardSpawned"));
            skills+=Is(rows[j],CLS(ns,"GameSimEventPlayerSkillEquipped"));
        }
        Object *player=FIELD(g,"Player"), *opponent=FIELD(g,"Opponent");
        ClassInfo *update=CLS(ns,"SimUpdatePlayer");
        if ((player && !Is(player,update)) || (opponent && !Is(opponent,update))) return nil;
        int a=Count(FIELD(player,"Attributes")), b=Count(FIELD(opponent,"Attributes"));
        int changes=Count(FIELD(g,"Cards"));
        if (a< -1 || b< -1 || changes< -1) return nil;
        [d setObject:@{@"事件":@(n),@"生成":@(spawn),@"技能装备":@(skills),
            @"双方属性":@[@(a),@(b)],@"卡更新":@(changes)} forKey:i ? @"收场" : @"开场"];
    }
    return d;
}

NSArray *NREncode(Object *seq,NSDictionary **summary,NSString **why) {
    double deadline=Now()+0.016;
    Codec c={0};
    if (!Resolve(&c,why) || !(*summary=Summary(seq,deadline,why))) return nil;
    NSMutableArray *out=[NSMutableArray array];
    NSUInteger total=0;
    for (int i=0;i<3;i++) {
        if (Now()>deadline) { *why=@"序列化超时"; return nil; }
        NSData *part=Encode(&c,FIELD(seq,slots[i]));
        if (!part || (total+=part.length)>NRLimit-65536) {
            *why=[NSString stringWithFormat:@"%@ 序列化异常、AOT 不可用或超限",[NSString stringWithUTF8String:slots[i]] ?: @""];
            return nil;
        }
        [out addObject:part];
    }
    if (Now()>deadline) { *why=@"序列化超时"; return nil; }
    return [out copy];
}

NSDictionary *NRDecodeSequence(NSArray *parts,NSDictionary *expected,BOOL lobby,NSString **why,Object **output) {
    double deadline=Now()+(lobby ? 2.0 : 0.032);
    Codec c={0};
    if (!Resolve(&c,why)) return nil;
    Object *objects[3]={0};
    for (int i=0;i<3;i++) {
        if (Now()>deadline) { *why=@"解码超时"; return nil; }
        objects[i]=Decode(&c,[parts objectAtIndex:i],i);
        if (!objects[i]) { *why=[NSString stringWithFormat:@"%@ 解码异常或类型错误",[NSString stringWithUTF8String:slots[i]] ?: @""]; return nil; }
    }
    *why=@"T1380 构造或三段引用错误";
    Object *seq=Construct(GAME("CombatSequenceMessages"),c.sequenceCtor,(void *[]){objects[0],objects[2],objects[1]});
    if (!seq) return nil;
    for (int i=0;i<3;i++) if (FIELD(seq,slots[i])!=objects[i]) return nil;
    NSDictionary *actual=Summary(seq,deadline,why);
    if (!actual) return nil;
    if (![actual isEqual:expected]) { *why=@"帧、事件、胜负、属性或集合摘要不一致"; return nil; }
    for (int i=0;i<3;i++) {
        if (Now()>deadline) { *why=@"重建超时"; return nil; }
        if (![Encode(&c,objects[i]) isEqual:[parts objectAtIndex:i]]) {
            *why=[NSString stringWithFormat:@"%@ 重编码字节不一致",[NSString stringWithUTF8String:slots[i]] ?: @""];
            return nil;
        }
    }
    if (Now()>deadline) { *why=@"重建超时"; return nil; }
    if (output) *output=seq;
    return actual;
}
