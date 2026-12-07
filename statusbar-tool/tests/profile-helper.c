#define usleep mock_sleep
#define main profilectl_main
#include "../profilectl.c"
#undef main
#undef usleep

static CFDictionaryRef mock_info;
static bool accepts, updates;
static CFStringRef resolved_profile_id;
static int checks;
int mock_sleep(useconds_t delay) { (void)delay; return 0; }
CFDictionaryRef ColorSyncDeviceCopyDeviceInfo(CFStringRef deviceClass, CFUUIDRef deviceID) {
    (void)deviceClass; (void)deviceID;
    return mock_info ? CFRetain(mock_info) : NULL;
}
bool ColorSyncDeviceSetCustomProfiles(CFStringRef deviceClass, CFUUIDRef deviceID, CFDictionaryRef profiles) {
    (void)deviceClass; (void)deviceID;
    if (accepts && updates) {
        if (mock_info) CFRelease(mock_info);
        CFTypeRef requested = CFDictionaryGetValue(profiles, kColorSyncDeviceDefaultProfileID);
        if (resolved_profile_id) {
            const void *defaultKey = kColorSyncDeviceDefaultProfileID;
            const void *defaultValue = resolved_profile_id;
            CFDictionaryRef factory = CFDictionaryCreate(NULL, &defaultKey, &defaultValue, 1,
                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            // Real ColorSync returns the registered ID, not the setter shortcut.
            const void *customKeys[] = { resolved_profile_id, CFSTR("unrelated-profile") };
            const void *customValues[] = { requested, CFSTR("ignore unrelated override") };
            CFDictionaryRef custom = CFDictionaryCreate(NULL, customKeys, customValues, 2,
                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            const void *keys[] = { kColorSyncFactoryProfiles, kColorSyncCustomProfiles };
            const void *values[] = { factory, custom };
            mock_info = CFDictionaryCreate(NULL, keys, values, 2,
                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            CFRelease(factory);
            CFRelease(custom);
        } else {
            const void *key = kColorSyncCustomProfiles;
            const void *value = profiles;
            mock_info = CFDictionaryCreate(NULL, &key, &value, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        }
    }
    return accepts;
}
static void expect_status(CFURLRef url, int expected) {
    checks++;
    int actual = set_profile("00000000-0000-4000-8000-000000000001", CFSTR("1"), url);
    if (actual != expected) {
        fprintf(stderr, "FAIL: profile helper check %d: %d != %d\n", checks, actual, expected);
        exit(1);
    }
}
int main(void) {
    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, CFSTR("/tmp/test-profile.icc"), kCFURLPOSIXPathStyle, false);
    accepts = false;
    expect_status(url, 1);
    accepts = true; updates = false;
    expect_status(url, 3);
    updates = true;
    expect_status(url, 0);
    updates = false;
    expect_status(NULL, 3);
    updates = true;
    expect_status(NULL, 0);
    resolved_profile_id = CFSTR("1");
    expect_status(url, 0);
    updates = false;
    expect_status(NULL, 3);
    updates = true;
    expect_status(NULL, 0);
    resolved_profile_id = CFSTR("HDMI HD");
    expect_status(url, 0);
    expect_status(NULL, 0);
    if (mock_info) CFRelease(mock_info);
    CFRelease(url);
    printf("PASS: %d ColorSync helper checks\n", checks);
}
