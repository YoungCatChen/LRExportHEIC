// Objective-C host booting Lightroom Classic's AgKernel + AgSubstrate Lua 5.1.
#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#include <execinfo.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "inspector.h"

typedef struct lua_State lua_State;
typedef struct AgVersionSetupInfo {
  char build[32];
  const char *version;
  int32_t product_id, reserved_2c;
  const char *app_registration_version, *product, *sapcode, *base_version;
  int32_t internal_major, internal_minor, internal_revision, internal_build;
  int32_t internal_beta, internal_extra[3];
} AgVersionSetupInfo;

enum { kLuaGlobalsIndex = -10002, kLuaTypeNumber = 3 };
extern void AgVersionSetup_init(const AgVersionSetupInfo *info);
extern void KrInit(void);
extern void KrHooks_setFOpenHook(FILE *(*hook)(const char *, const char *));
extern void AgSubstrate_init(void);
extern void AgSubstrate_setSharedDebugger(void *debugger);
extern void *AgLuaUniverse_createMainUniverse(void *debugger);
extern lua_State *AgLuaState_open(void *universe);
extern int luaL_loadfile(lua_State *L, const char *filename);
extern int lua_pcall(lua_State *L, int nargs, int nresults, int errfunc);
extern void lua_createtable(lua_State *L, int narr, int nrec);
extern void lua_pushstring(lua_State *L, const char *s);
extern void lua_setfield(lua_State *L, int idx, const char *k);
extern void lua_getfield(lua_State *L, int idx, const char *k);
extern int lua_type(lua_State *L, int idx);
extern ptrdiff_t lua_tointeger(lua_State *L, int idx);
extern const char *lua_tolstring(lua_State *L, int idx, size_t *len);
extern void lua_settop(lua_State *L, int idx);
extern void lua_insert(lua_State *L, int idx);

static char gNoPic[1024], gNoSup[1024];
static int HasPrefix(const char *p, const char *pre) {
  size_t n = (p && pre) ? strlen(pre) : 0;
  return n > 0 && strncmp(p, pre, n) == 0 && (p[n] == '\0' || p[n] == '/');
}
static FILE *GuardedFOpen(const char *path, const char *mode) {
  if (HasPrefix(path, gNoPic) || HasPrefix(path, gNoSup)) {
    fprintf(stderr, "FATAL: Blocked access to user Lightroom path: %s\n", path);
    _exit(98);
  }
  return fopen(path, mode);
}
static void OnFatal(int sig) {
  void *frames[64];
  backtrace_symbols_fd(frames, backtrace(frames, 64), STDERR_FILENO);
  _exit(128 + sig);
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    setvbuf(stdout, NULL, _IONBF, 0);
    setvbuf(stderr, NULL, _IONBF, 0);
    signal(SIGABRT, OnFatal);
    signal(SIGSEGV, OnFatal);
    signal(SIGBUS, OnFatal);
    if (argc < 7) return 2;

    const char *h = [NSHomeDirectory() fileSystemRepresentation];
    snprintf(gNoPic, sizeof(gNoPic), "%s/Pictures/Lightroom", h);
    snprintf(gNoSup, sizeof(gNoSup), "%s/Library/Application Support/Adobe/Lightroom", h);

    NSString *appPath = [NSString stringWithUTF8String:argv[6]];
    NSString *plistPath =
        [appPath stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
    NSString *shortVer = info[@"CFBundleShortVersionString"] ?: @"15.6";
    NSString *buildVer = info[@"CFBundleVersion"] ?: @"202609251514-f839cde9";
    int32_t major = 15, minor = 6, rev = 0;
    sscanf([shortVer UTF8String], "%d.%d.%d", &major, &minor, &rev);
    AgVersionSetupInfo v = {{0}, [shortVer UTF8String], 160, 0, "6.0",
                            "LRExportHEIC_Lua_TestHost", "LTRM", "8.3",
                            major, minor, rev, 0, -1, {0, 0, 0}};
    strlcpy(v.build, [buildVer UTF8String], sizeof(v.build));
    AgVersionSetup_init(&v);
    KrInit();
    KrHooks_setFOpenHook(GuardedFOpen);
    AgSubstrate_init();
    AgSubstrate_setSharedDebugger(NULL);
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

    void *u = AgLuaUniverse_createMainUniverse(NULL);
    lua_State *L = u ? AgLuaState_open(u) : NULL;
    if (!L) return 1;
    InstallOffscreenInspector(L, kLuaGlobalsIndex);

    const char *ks[] = {"scriptPath", "pluginPath", "fixturesDir", "toolBin",
                        "workDir", "lrcApp", "mode", "filter"};
    lua_createtable(L, 0, 8);
    for (int i = 0; i < 8; i++) {
      lua_pushstring(L, (i + 1 < argc) ? argv[i + 1] : "");
      lua_setfield(L, -2, ks[i]);
    }
    lua_setfield(L, kLuaGlobalsIndex, "__HOST_CONFIG");

    lua_getfield(L, kLuaGlobalsIndex, "debug");
    lua_getfield(L, -1, "traceback");
    lua_insert(L, -2);
    lua_settop(L, -2);
    if (luaL_loadfile(L, argv[1]) != 0 || lua_pcall(L, 0, 0, -2) != 0) {
      fprintf(stderr, "Error:\n%s\n", lua_tolstring(L, -1, NULL));
      return 1;
    }
    lua_settop(L, 0);

    NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:120.0];
    while ([[NSDate date] compare:dl] == NSOrderedAscending) {
      @autoreleasepool {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
      }
      lua_getfield(L, kLuaGlobalsIndex, "__SUITE_EXIT_CODE");
      if (lua_type(L, -1) == kLuaTypeNumber) return (int)lua_tointeger(L, -1);
      lua_settop(L, 0);
    }
    return 1;
  }
}
