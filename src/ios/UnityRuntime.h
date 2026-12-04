#pragma once

#import <Foundation/Foundation.h>
#include <stdbool.h>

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
    X(class_get_field_from_name, FieldInfo *, (ClassInfo *, const char *)) \
    X(class_get_method_from_name, const MethodInfo *, (ClassInfo *, const char *, int)) \
    X(class_get_methods, const MethodInfo *, (ClassInfo *, void **)) \
    X(method_get_name, const char *, (const MethodInfo *)) \
    X(method_get_param_count, uint32_t, (const MethodInfo *)) \
    X(method_get_param, const Type *, (const MethodInfo *, uint32_t)) \
    X(type_get_object, Object *, (const Type *)) \
    X(field_get_value_object, Object *, (FieldInfo *, Object *)) \
    X(runtime_invoke, Object *, (const MethodInfo *, void *, void **, Exception **)) \
    X(object_get_class, ClassInfo *, (Object *)) \
    X(object_new, Object *, (ClassInfo *)) \
    X(object_unbox, void *, (Object *)) \
    X(string_new, Object *, (const char *)) \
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

BOOL BindUnity(void);
ClassInfo *FindClass(const char *space, const char *name);
const MethodInfo *Method(ClassInfo *klass, const char *name, int count);
const MethodInfo *Overload(ClassInfo *owner, const char *name, int count, unsigned index, ClassInfo *parameter);
Object *Call(const MethodInfo *method, void *object, void **args, BOOL *succeeded);
Object *Get(Object *object, const char *getter);
