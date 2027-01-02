#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    unsigned attempts;
    double next;
} FontRetry;

bool BPPFontAttempt(FontRetry *retry, double now, bool reset);
bool BPPFontEligible(bool loaded, bool chineseRule, int mode, int enabled);
bool BPPHudCovered(int search, int newDay);
bool BPPHudRefresh(bool periodic, bool changing, bool previous);
#ifdef __OBJC__
#import <Foundation/Foundation.h>
void BPPFontTick(NSString *scene, double now);
#endif
