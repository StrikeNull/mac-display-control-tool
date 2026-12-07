#define usleep mock_sleep
#define main hdrctl_main
#include "../hdrctl.c"
#undef main
#undef usleep

static bool core_supported, sky_supported, core_enabled, sky_enabled;
static bool core_accepts, sky_accepts;
static int checks;

int mock_sleep(useconds_t delay) { (void)delay; return 0; }
bool CoreDisplay_Display_SupportsHDRMode(CGDirectDisplayID id) { (void)id; return core_supported; }
bool SLSDisplaySupportsHDRMode(CGDirectDisplayID id) { (void)id; return sky_supported; }
bool CoreDisplay_Display_IsHDRModeEnabled(CGDirectDisplayID id) { (void)id; return core_enabled; }
bool SLSDisplayIsHDRModeEnabled(CGDirectDisplayID id) { (void)id; return sky_enabled; }
bool CoreDisplay_Display_SetHDRModeEnabled(CGDirectDisplayID id, bool enabled) {
    (void)id; if (core_accepts) core_enabled = enabled; return core_accepts;
}
bool SLSDisplaySetHDRModeEnabled(CGDirectDisplayID id, bool enabled) {
    (void)id; if (sky_accepts) sky_enabled = enabled; return sky_accepts;
}
static void expect_toggle(const char *command, int expected) {
    char *argv[] = {"hdrctl", (char *)command, "2"};
    checks++;
    if (hdrctl_main(3, argv) != expected) {
        fprintf(stderr, "FAIL: HDR helper check %d\n", checks);
        exit(1);
    }
}
int main(void) {
    core_supported = sky_supported = true;
    core_enabled = false; sky_enabled = true;
    expect_toggle("off", 1);
    core_enabled = true; sky_enabled = false;
    expect_toggle("off", 1);
    core_supported = sky_supported = false;
    core_enabled = sky_enabled = false;
    expect_toggle("off", 1);
    sky_supported = true;
    expect_toggle("off", 0);
    core_supported = true;
    core_accepts = sky_accepts = true;
    expect_toggle("on", 0);
    expect_toggle("off", 0);
    printf("PASS: %d HDR helper checks\n", checks);
}
