#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { NRLimit = 32*1024*1024 };
// Metadata, spawn, combat, despawn. NRLoad returns ownership of all four slices.
typedef struct { const void *data[4]; uint32_t size[4]; } NRParts;
bool NRSave(const char *path, const char *battle, const NRParts *parts, size_t *written);
void *NRLoad(const char *path, const char *battle, NRParts *parts);
int NRDelete(const char *path);
