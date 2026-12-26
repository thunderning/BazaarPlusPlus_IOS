#include "AudioBankPolicy.h"

#include <ctype.h>
#include <string.h>
#include <strings.h>

bool BPPAudioConfirmIdle(BPPAudioIdleState *state, bool idle) {
    bool confirmed = state->idle && idle;
    state->idle = idle;
    return confirmed;
}

typedef struct {
    const char *start;
    size_t length;
} AudioBankName;

static AudioBankName TrimBankName(const char *name) {
    if (!name) return (AudioBankName){0};
    while (isspace((unsigned char)*name)) name++;
    size_t length = strlen(name);
    while (length && isspace((unsigned char)name[length - 1])) length--;
    return (AudioBankName){name, length};
}

static bool MatchesProtected(AudioBankName name, const char *const *list, size_t count) {
    for (size_t i = 0; list && i < count; i++) {
        AudioBankName candidate = TrimBankName(list[i]);
        if (candidate.length == name.length &&
            !strncasecmp(name.start, candidate.start, name.length)) return true;
    }
    return false;
}

bool BPPAudioIsProtectedBank(const char *name, const char *const *core, size_t coreCount) {
    static const char *const builtIn[] = {
        "Master", "Master.strings", "Master.assets", "Common", "Common.assets",
        "Menu", "Menu.assets", "SFX", "SFX.assets", "UI", "UI.assets"
    };
    AudioBankName trimmed = TrimBankName(name);
    return !trimmed.length || MatchesProtected(trimmed, builtIn, sizeof builtIn / sizeof *builtIn)
        || MatchesProtected(trimmed, core, coreCount);
}

static bool ContainsExactName(const char *name, const char *const *list, size_t count) {
    for (size_t i = 0; list && i < count; i++)
        if (list[i] && !strcmp(name, list[i])) return true;
    return false;
}

size_t BPPAudioSelectMusicBanks(const char **names, size_t count,
                                const char *const *core, size_t coreCount,
                                const char *const *pending, size_t pendingCount) {
    if (!names) return 0;
    size_t selected = 0;
    for (size_t i = 0; i < count; i++) {
        const char *name = names[i];
        if (BPPAudioIsProtectedBank(name, core, coreCount) ||
            ContainsExactName(name, pending, pendingCount) ||
            ContainsExactName(name, names, selected)) continue;
        names[selected++] = name;
    }
    return selected;
}
