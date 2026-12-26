#include "AudioBankPolicy.h"

#include <assert.h>
#include <string.h>

#define AUDIO_COUNT(a) (sizeof(a) / sizeof((a)[0]))

static void TestProtection(void) {
    const char *builtIn[] = {
        " Master ", "MASTER.strings", "master.ASSETS", "common", "Common.assets\n",
        "Menu", "menu.assets", "sFx", "\tSFX.assets", "ui", "UI.ASSETS"
    };
    for (size_t i = 0; i < AUDIO_COUNT(builtIn); i++)
        assert(BPPAudioIsProtectedBank(builtIn[i], NULL, 0));
    assert(BPPAudioIsProtectedBank(NULL, NULL, 0));
    assert(BPPAudioIsProtectedBank("", NULL, 0));
    assert(BPPAudioIsProtectedBank(" \t\r\n\v\f", NULL, 0));
    const char *core[] = {NULL, "", "  ", "LiveMaster", "LiveCommon", " Board_01 "};
    assert(BPPAudioIsProtectedBank(" board_01\n", core, AUDIO_COUNT(core)));
    assert(BPPAudioIsProtectedBank("LIVECOMMON", core, AUDIO_COUNT(core)));
    assert(!BPPAudioIsProtectedBank("Board_010", core, AUDIO_COUNT(core)));
    assert(!BPPAudioIsProtectedBank("Master.music", core, AUDIO_COUNT(core)));
    assert(!BPPAudioIsProtectedBank("Tutorial", NULL, 0));
}

static void TestMusicSelection(void) {
    const char *core[] = {"board"};
    const char *pending[] = {NULL, "Intro"};
    const char *music[] = {NULL, "UI", "A", " BOARD ", "Intro", "A", "a", " A ", "intro", "A", ""};
    size_t count = BPPAudioSelectMusicBanks(music, AUDIO_COUNT(music), core, 1, pending, 2);
    assert(count == 4);
    assert(!strcmp(music[0], "A") && !strcmp(music[1], "a"));
    assert(!strcmp(music[2], " A ") && !strcmp(music[3], "intro"));
    assert(BPPAudioSelectMusicBanks(music, count, NULL, 0, NULL, 0) == count);
    assert(!BPPAudioSelectMusicBanks(NULL, 1, NULL, 0, NULL, 0));
    assert(!BPPAudioSelectMusicBanks(music, 0, NULL, 0, NULL, 0));
}

static void TestIdle(void) {
    BPPAudioIdleState state = {0};
    assert(!BPPAudioConfirmIdle(&state, true));
    assert(!BPPAudioConfirmIdle(&state, false));
    assert(!BPPAudioConfirmIdle(&state, true));
    assert(BPPAudioConfirmIdle(&state, true));
    assert(BPPAudioConfirmIdle(&state, true));
    assert(!BPPAudioConfirmIdle(&state, false));
    assert(!BPPAudioConfirmIdle(&state, false));
    assert(!BPPAudioConfirmIdle(&state, true));
    assert(BPPAudioConfirmIdle(&state, true));
}

int main(void) {
    TestProtection();
    TestMusicSelection();
    TestIdle();
    return 0;
}
