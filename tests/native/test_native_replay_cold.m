// Link NativeReplayCodec.m without Unity. Exercise the public cold rebuild path
// through Options and None up to the first Deserialize call. No game data needed.
#import "NativeReplayCodec.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

struct Il2CppClass { const char *ns,*name; };
struct Il2CppObject { ClassInfo *type; };
struct MethodInfo { ClassInfo *owner; const char *name; ClassInfo *result; bool isStatic; ClassInfo *args[4]; };
static ClassInfo config={"BazaarGameShared","MessagePackConfig"};
static ClassInfo opts={"MessagePack","MessagePackSerializerOptions"};
static ClassInfo token={"System.Threading","CancellationToken"};
static ClassInfo runtime={"System","RuntimeType"}, handle={"System","RuntimeTypeHandle"};
static ClassInfo helpers={"System.Runtime.CompilerServices","RuntimeHelpers"}, unit={"System","Void"};
static Object options={&opts}, none={&token}, reflection={&runtime}, boxed={&handle};
static ClassInfo byteType={"System","Byte"}, bytes={"System","Byte[]"}, type={"System","Type"};
static ClassInfo obj={"System","Object"}, stream={"System.IO","Stream"}, memory={"System.IO","MemoryStream"};
static ClassInfo serializer={"MessagePack","MessagePackSerializer"}, sequence={"TheBazaar","CombatSequenceMessages"};
static ClassInfo game={"BazaarGameShared.Infra.Messages","NetMessageGameSim"};
static ClassInfo combat={"BazaarGameShared.Infra.Messages","NetMessageCombatSim"};
static Object input={&memory}, gameType={&runtime};
static struct { Object header; unsigned char data; } array={{&bytes},0};
static MethodInfo methods[]={
    {&token,"get_None",&token,true,{NULL}},
    {&runtime,"get_TypeHandle",&handle,false,{NULL}},
    {&helpers,"RunClassConstructor",&unit,true,{&handle}},
    {&memory,".ctor",&unit,false,{&bytes}},
    {&serializer,"Deserialize",&obj,true,{&type,&stream,&opts,&token}},
    {&serializer,"Serialize",&bytes,true,{&type,&obj,&opts,&token}},
    {&sequence,".ctor",&unit,false,{&game,&game,&combat}},
};
static bool ready,initError,skipInit,noNone;
static Object *field=&options;
static unsigned initializations, reads, noneCalls, decodes;
static ClassInfo *missing;
static bool initialized(const ClassInfo *k) { return k==&config && ready; }
static ClassInfo *objectType(Object *o) { return o->type; }
static bool valueType(ClassInfo *k) { return k==&token || k==&handle; }
static const MethodInfo *next(ClassInfo *k,void **it) {
    MethodInfo *m=*it ? (MethodInfo *)*it+1 : methods;
    for (;m<methods+sizeof methods/sizeof *methods;m++)
        if (m->owner==k) return *it=m;
    return NULL;
}
static const char *methodName(const MethodInfo *m) { return m->name; }
static uint32_t arity(const MethodInfo *m) { unsigned i=0; while (i<4 && m->args[i]) i++; return i; }
static uint32_t flags(const MethodInfo *m,uint32_t *impl) { (void)impl; return m->isStatic ? 16 : 0; }
static const Type *result(const MethodInfo *m) { return (const Type *)m->result; }
static const Type *param(const MethodInfo *m,uint32_t i) { assert(i<arity(m)); return (const Type *)m->args[i]; }
static ClassInfo *fromType(const Type *t) { return (ClassInfo *)t; }
static const Type *typeOf(ClassInfo *k) { assert(k==&config || k==&game); return (const Type *)k; }
static Object *reflect(const Type *t) { return fromType(t)==&config ? &reflection : &gameType; }
static void *unbox(Object *o) { assert(o==&boxed || o==&none); return o==&boxed ? &config : &token; }
static Object *newArray(ClassInfo *k,uintptr_t n) { assert(k==&byteType && n<=1); return &array.header; }
static Object *newStream(ClassInfo *k) { assert(k==&memory); return &input; }
static uint32_t length(Object *o) { assert(o==&array.header); return 1; }
static uint32_t headerSize(void) { return sizeof(Object); }
UnityApi unity={.array_new=newArray,.object_new=newStream,.array_length=length,.array_object_header_size=headerSize,
    .class_is_inited=initialized,.object_get_class=objectType,.class_is_valuetype=valueType,
    .class_get_methods=next,.method_get_name=methodName,.method_get_param_count=arity,
    .method_get_flags=flags,.method_get_return_type=result,.class_from_type=fromType,
    .class_get_type=typeOf,.type_get_object=reflect,.object_unbox=unbox,.method_get_param=param};

ClassInfo *FindClass(const char *ns,const char *name) {
    ClassInfo *all[]={&config,&opts,&token,&runtime,&handle,&helpers,&unit,
        &byteType,&type,&obj,&stream,&memory,&serializer,&sequence,&game,&combat};
    for (unsigned i=0;i<sizeof all/sizeof *all;i++)
        if (all[i]!=missing && !strcmp(ns,all[i]->ns) && !strcmp(name,all[i]->name)) return all[i];
    return NULL;
}
Object *UnityStaticFieldObject(ClassInfo *k,const char *name) {
    // Mirror UnityRuntime's .cctor guard for this class.
    if (!initialized(k)) return NULL;
    assert(!strcmp(name,"Options"));
    reads++;
    return field;
}
BOOL UnityIsKind(Object *o,ClassInfo *k) { return o && o->type==k; }
Object *Call(const MethodInfo *m,void *target,void **args,BOOL *ok) {
    if (!m) return NULL;
    if (m==&methods[1]) {
        assert(target==&reflection && !args);
        return &boxed;
    }
    if (m==&methods[2]) {
        assert(!target && args && args[0]==&config && !ready && ok);
        initializations++;
        *ok=!initError;
        ready=!skipInit && !initError;
        return NULL;
    }
    if (m==&methods[3]) {
        assert(target==&input && args[0]==&array.header && array.data==42);
        *ok=YES;
        return NULL;
    }
    if (m==&methods[4]) {
        assert(!target && args[0]==&gameType && args[1]==&input);
        assert(args[2]==&options && args[3]==&token);
        decodes++;
        return NULL;
    }
    assert(m==&methods[0] && !target && !args);
    noneCalls++;
    return noNone ? NULL : &none;
}
Object *UnityFieldObject(Object *o,const char *n) { (void)o;(void)n;abort(); }
BOOL UnityFieldInt32(Object *o,const char *n,int32_t *v) { (void)o;(void)n;(void)v;abort(); }
BOOL UnityReadInt32(Object *o,int32_t *v) { (void)o;(void)v;abort(); }
BOOL UnityUnboxInt32(Object *o,int32_t *v) { (void)o;(void)v;abort(); }
Object *Get(Object *o,const char *n) { (void)o;(void)n;abort(); }

static NSString *rebuild(void) {
    NSString *why=nil;
    NSData *part=[NSData dataWithBytes:"*" length:1];
    assert(!NRRebuild(@[part,part,part],@{},&why));
    return why;
}
int main(void) {
    @autoreleasepool {
        for (unsigned i=1;i<=2;i++) {
            NSString *why=rebuild();
            assert(initializations==1 && reads==i && noneCalls==i && decodes==i);
            assert([why hasPrefix:@"SpawnMessage"]); // intentional stop at the first decode
        }
        ready=false;
        missing=&config;
        assert([rebuild() isEqual:@"缺少 MessagePackConfig 类"]);
        missing=&opts;
        assert([rebuild() isEqual:@"缺少 MessagePackSerializerOptions 类"]);
        missing=&token;
        assert([rebuild() isEqual:@"缺少 CancellationToken 类型"]);
        missing=&helpers;
        assert([rebuild() isEqual:@"MessagePackConfig 初始化入口不可用"]);
        missing=NULL;
        assert(initializations==1);
        initError=true;
        assert([rebuild() isEqual:@"MessagePackConfig 初始化失败"]);
        initError=false;
        skipInit=true;
        assert([rebuild() isEqual:@"MessagePackConfig 初始化失败"]);
        assert(reads==2 && initializations==3);
        ready=true;
        field=NULL;
        assert([rebuild() isEqual:@"MessagePackConfig.Options 为空或不可读"]);
        field=&none;
        assert([rebuild() isEqual:@"MessagePackConfig.Options 类型不符"]);
        field=&options;
        noNone=true;
        assert([rebuild() isEqual:@"CancellationToken.None 不可用"]);
        assert(initializations==3 && reads==5 && noneCalls==3 && decodes==2);
        puts("Cold and warm rebuild reached Deserialize with Options and None. Startup failures stopped safely.");
    }
}
