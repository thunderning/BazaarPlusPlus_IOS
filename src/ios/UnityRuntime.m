#import "UnityRuntime.h"
#include <dlfcn.h>

UnityApi unity;

BOOL BindUnity(void) {
#define BIND(name, result, args) \
    if (!unity.name) unity.name = (__typeof__(unity.name))dlsym(RTLD_DEFAULT, "il2cpp_" #name); \
    if (!unity.name) return NO;
    UNITY_API(BIND)
#undef BIND
    return unity.domain_get() && unity.thread_current();
}

ClassInfo *FindClass(const char *space, const char *name) {
    static NSMutableDictionary<NSString *, NSValue *> *classes;
    if (!classes) classes = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%s.%s", space, name];
    ClassInfo *existing = [classes[key] pointerValue];
    if (existing) return existing;
    size_t count = 0;
    const Assembly **assemblies = unity.domain_get_assemblies(unity.domain_get(), &count);
    for (size_t i = 0; assemblies && i < count; i++) {
        ClassInfo *klass = unity.class_from_name(unity.assembly_get_image(assemblies[i]), space, name);
        if (klass) {
            classes[key] = [NSValue valueWithPointer:klass];
            return klass;
        }
    }
    return NULL;
}

const MethodInfo *Method(ClassInfo *klass, const char *name, int count) {
    return klass ? unity.class_get_method_from_name(klass, name, count) : NULL;
}

const MethodInfo *Overload(ClassInfo *owner, const char *name, int count, unsigned index, ClassInfo *parameter) {
    if (!owner || !parameter) return NULL;
    void *iter = NULL;
    const MethodInfo *method;
    while ((method = unity.class_get_methods(owner, &iter))) {
        if (unity.method_get_param_count(method) == (uint32_t)count &&
            strcmp(unity.method_get_name(method), name) == 0 &&
            unity.class_from_type(unity.method_get_param(method, index)) == parameter) return method;
    }
    return NULL;
}

Object *Call(const MethodInfo *method, void *object, void **args, BOOL *succeeded) {
    Exception *exception = NULL;
    Object *value = method ? unity.runtime_invoke(method, object, args, &exception) : NULL;
    if (succeeded) *succeeded = method && !exception;
    return exception ? NULL : value;
}

Object *Get(Object *object, const char *getter) {
    return object ? Call(Method(unity.object_get_class(object), getter, 0), object, NULL, NULL) : NULL;
}
