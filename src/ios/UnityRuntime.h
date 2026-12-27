#pragma once

#import <Foundation/Foundation.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct Il2CppObject Object;
typedef struct Il2CppClass ClassInfo;
typedef struct Il2CppImage Image;
typedef struct Il2CppAssembly Assembly;
typedef struct Il2CppDomain Domain;
typedef struct Il2CppType Type;
typedef struct Il2CppException Exception;
typedef struct MethodInfo MethodInfo;
typedef struct FieldInfo FieldInfo;
typedef uintptr_t GCHandle;

#define UNITY_API(X) \
    X(domain_get, Domain *, (void)) \
    X(domain_get_assemblies, const Assembly **, (const Domain *, size_t *)) \
    X(assembly_get_image, const Image *, (const Assembly *)) \
    X(class_from_name, ClassInfo *, (const Image *, const char *, const char *)) \
    X(class_get_type, const Type *, (ClassInfo *)) \
    X(class_from_type, ClassInfo *, (const Type *)) \
    X(class_is_assignable_from, bool, (ClassInfo *, ClassInfo *)) \
    X(class_is_inited, bool, (const ClassInfo *)) \
    X(class_get_name, const char *, (ClassInfo *)) \
    X(class_get_parent, ClassInfo *, (ClassInfo *)) \
    X(class_is_valuetype, bool, (ClassInfo *)) \
    X(class_get_rank, uint32_t, (ClassInfo *)) \
    X(class_get_element_class, ClassInfo *, (ClassInfo *)) \
    X(class_value_size, int32_t, (ClassInfo *, uint32_t *)) \
    X(class_get_field_from_name, FieldInfo *, (ClassInfo *, const char *)) \
    X(class_get_method_from_name, const MethodInfo *, (ClassInfo *, const char *, int)) \
    X(class_get_methods, const MethodInfo *, (ClassInfo *, void **)) \
    X(method_get_name, const char *, (const MethodInfo *)) \
    X(method_get_param_count, uint32_t, (const MethodInfo *)) \
    X(method_get_param, const Type *, (const MethodInfo *, uint32_t)) \
    X(method_get_flags, uint32_t, (const MethodInfo *, uint32_t *)) \
    X(method_get_class, ClassInfo *, (const MethodInfo *)) \
    X(method_get_return_type, const Type *, (const MethodInfo *)) \
    X(type_get_object, Object *, (const Type *)) \
    X(field_get_flags, int, (FieldInfo *)) \
    X(field_get_offset, size_t, (FieldInfo *)) \
    X(field_get_type, const Type *, (FieldInfo *)) \
    X(field_get_value_object, Object *, (FieldInfo *, Object *)) \
    X(field_static_get_value, void, (FieldInfo *, void *)) \
    X(runtime_invoke, Object *, (const MethodInfo *, void *, void **, Exception **)) \
    X(object_get_class, ClassInfo *, (Object *)) \
    X(object_get_virtual_method, const MethodInfo *, (Object *, const MethodInfo *)) \
    X(object_new, Object *, (ClassInfo *)) \
    X(object_unbox, void *, (Object *)) \
    X(value_box, Object *, (ClassInfo *, void *)) \
    X(string_new, Object *, (const char *)) \
    X(string_length, int32_t, (Object *)) \
    X(string_chars, const uint16_t *, (Object *)) \
    X(array_new, Object *, (ClassInfo *, uintptr_t)) \
    X(array_length, uint32_t, (Object *)) \
    X(array_object_header_size, uint32_t, (void)) \
    X(gchandle_new, GCHandle, (Object *, bool)) \
    X(gchandle_get_target, Object *, (GCHandle)) \
    X(gchandle_free, void, (GCHandle)) \
    X(thread_current, void *, (void))

#define MEMBER(name, result, args) result (*name) args;
typedef struct { UNITY_API(MEMBER) } UnityApi;
extern UnityApi unity;
#undef MEMBER

// Atomic after the initial preferences read. Guard message construction on hot paths.
BOOL BPPDebugLogIsEnabled(void);
void BPPDebugLogSetEnabled(BOOL enabled);
#ifdef __BLOCKS__
// Completion runs on the diagnostics queue. Dispatch expensive work elsewhere.
void BPPDiagnosticSnapshotAsync(BOOL contents, void (^completion)(NSString *cache, NSDictionary *snapshot));
#endif
// Only fixed labels, validated enums, counts and status flags. No user or network content.
void BPPDebugLog(NSString *tag, NSString *message);

BOOL BindUnity(void);
ClassInfo *FindClass(const char *space, const char *name);
ClassInfo *FindClassIn2(const char *ns1, const char *ns2, const char *name);
ClassInfo *FindClassIn3(const char *ns1, const char *ns2, const char *ns3, const char *name);
const MethodInfo *Method(ClassInfo *klass, const char *name, int count);
const MethodInfo *Overload(ClassInfo *owner, const char *name, int count, unsigned index, ClassInfo *parameter);
Object *Call(const MethodInfo *method, void *object, void **args, BOOL *succeeded);
Object *Get(Object *object, const char *getter);
void UnitySetArg(Object *target, const char *name, void *arg);
void UnitySetProperty(Object *target, const char *name, void *value);

Object *UnityFieldObject(Object *object, const char *name);
BOOL UnityReadReferenceField(Object *object, const char *name, Object **outValue);
typedef enum {
    UnityBoolUnavailable, UnityBoolInstance, UnityBoolStatic, UnityBoolColdDefault
} UnityBoolRead;
// Only for flags whose uninitialized static default is known to be false.
UnityBoolRead UnityReadBoolWithColdDefault(ClassInfo *owner, Object *instance,
                                         const char *name, BOOL *outValue);
BOOL UnityReplaceInt32Field(Object *object, const char *name, int32_t expected, int32_t replacement);
BOOL UnityFieldBool(Object *object, const char *name, BOOL *outValue);
BOOL UnityFieldInt32(Object *object, const char *name, int32_t *outValue);
BOOL UnityFieldFloat(Object *object, const char *name, float *outValue);

Object *UnityStaticProperty(ClassInfo *klass, const char *name);
Object *UnityStaticFieldObject(ClassInfo *klass, const char *name);
Object *UnityStaticGetter(ClassInfo *klass, const char *name);
BOOL UnityStaticSetter1(ClassInfo *klass, const char *name, void *arg);

BOOL UnityIsClass(Object *object, const char *systemName);
BOOL UnityIsKind(Object *object, ClassInfo *klass);
BOOL UnityUnboxBool(Object *value);
BOOL UnityUnboxInt32(Object *value, int32_t *outValue);
BOOL UnityReadInt32(Object *value, int32_t *outValue);
NSNumber *UnityBoxedInt(Object *value);
NSNumber *UnityBoxedUInt(Object *value);
BOOL UnityUnboxFloat(Object *value, float *outFloat);
NSString *UnityManagedString(Object *object);
BOOL UnityIsActiveInHierarchy(Object *component);

NSString *UnityEnumName(Object *value);
Object *UnityNamedEnum(ClassInfo *enumType, const char *name);
NSArray<NSValue *> *UnityObjectsInList(Object *list, ClassInfo *elementType);

NSArray<NSValue *> *UnityComponentsInChildren(Object *component, ClassInfo *type);
Object *UnityCloneInactiveTransform(Object *transform, Object *parent);
void UnityDestroyImmediate(Object *object);

BOOL UnitySetObjectField(Object *target, const char *name, Object *value);
BOOL UnityHasGCWriteBarrier(void);
void UnityGCWriteBarrierSet(Object *object, void **slot, void *value);

Object *UnityCreateSessionAction(uintptr_t key,void (*callback)(uintptr_t,const MethodInfo *));
Object *UnityCreateInvokeDelegate(ClassInfo *delegateType, int invokeArity,
                                    const uint32_t expected[5], void *callback);
Object *UnityCreateTriggerDelegate(ClassInfo *delegateType, const MethodInfo *trigger,
                                     size_t offsetInsns, const uint32_t *expected,
                                     size_t expectedCount, void *callback, NSString **outError);

Object *UnityService(const char *space, const char *name);
Object *UnityActiveInstance(ClassInfo *type);
BOOL UnityDropdownOptions(Object *choice, NSArray<NSString *> *labels);
Object *UnityReflectedPair(ClassInfo *type, const char *name, bool isStatic);
Object *UnityInvokePair(Object *method, Object *target, Object *first, Object *second);
