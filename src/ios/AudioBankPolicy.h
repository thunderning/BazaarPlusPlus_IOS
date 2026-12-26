#pragma once

#include <stdbool.h>
#include <stddef.h>

typedef struct {
    bool idle;
} BPPAudioIdleState;

bool BPPAudioConfirmIdle(BPPAudioIdleState *state, bool idle);
bool BPPAudioIsProtectedBank(const char *name, const char *const *core, size_t coreCount);

// Compact in place, preserving original spelling and order. Pending names use
// the same exact comparison as registered keys, unlike the protection list.
size_t BPPAudioSelectMusicBanks(const char **names, size_t count,
                                const char *const *core, size_t coreCount,
                                const char *const *pending, size_t pendingCount);
