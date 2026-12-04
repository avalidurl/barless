// barless: keep the MacBook Touch Bar backlight off, event-driven.
//
// Instead of re-asserting "off" in a tight loop, barless sleeps until something
// tells it the bar may have lit up, then turns it off again and verifies:
//
//   * DFRBrightnessClient display-state callback (the bar itself changed state)
//   * IOKit interest notifications on the backlight-dfr AppleARMBacklight service
//   * system wake (IORegisterForSystemPower), screen wake, session active and
//     screen unlock (NSWorkspace / distributed notifications)
//   * ControlStrip exiting or relaunching (kqueue process watch)
//   * a slow, coalesced safety timer (default 2 s, with generous leeway)
//
// Apple's DFRBrightness.framework is private; see README.md.

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOMessage.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <libproc.h>
#import <mach/mach_time.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdarg.h>
#import <stdio.h>
#import <sys/time.h>
#import <string.h>
#import <unistd.h>

#define BARLESS_VERSION "0.2.0"
#define DEFAULT_INTERVAL 2.0
#define BURST_TRIES 5
#define BURST_STEP_NS (100 * NSEC_PER_MSEC)
#define KILL_AFTER_TRY 3            // kill ControlStrip only if still lit after this many tries
#define KILL_MIN_GAP_SECONDS 10.0   // never kill ControlStrip more often than this
// After turnOff the display state flips at once, but the backlight's IOKit power
// state takes ~0.7 s to fall to 0. Do not call the bar "lit" because of that lag.
#define SETTLE_SECONDS 1.5

static id gClient;
static BOOL gVerbose, gForeground, gSelfTest;
static double gInterval = DEFAULT_INTERVAL;

static IONotificationPortRef gPort;
static io_service_t gBacklight;           // AppleARMBacklight under backlight-dfr
static io_connect_t gPowerRoot;
static dispatch_source_t gTimer, gCSWatch;   // gCSWatch: kqueue exit watch on ControlStrip

static BOOL gBurstActive, gPendingRecheck, gLastBurstFailed;
static int gLastLit = -1;                 // for logging state changes only
static CFAbsoluteTime gLastKill, gLastApply;

// Self-test bookkeeping.
static uint64_t gSelfTestStart;           // mach_absolute_time at wake attempt, 0 = idle
static int gSelfTestEvents, gSelfTestApplied;
static uint64_t gSelfTestLitAt;           // first time the handler saw the bar lit

// ---------------------------------------------------------------- logging --

static void logf_(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logf_(const char *fmt, ...) {
  char msg[256];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(msg, sizeof msg, fmt, ap);
  va_end(ap);
  @autoreleasepool {
    char ts[40], base[32];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    struct tm tmv;
    localtime_r(&tv.tv_sec, &tmv);
    strftime(base, sizeof base, "%Y-%m-%d %H:%M:%S", &tmv);
    snprintf(ts, sizeof ts, "%s.%03d", base, (int)(tv.tv_usec / 1000));
    if (gForeground) fprintf(stderr, "%s %s\n", ts, msg);
    const char *over = getenv("BARLESS_LOG");   // lets tests keep their own log file
    NSString *path = over ? [NSString stringWithUTF8String:over]
                          : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/barless.log"];
    FILE *f = fopen([path fileSystemRepresentation], "a");
    if (!f) return;
    fprintf(f, "%s %s\n", ts, msg);
    fclose(f);
  }
}

#define VLOG(...) do { if (gVerbose) logf_(__VA_ARGS__); } while (0)

static double msSince(uint64_t t0) {
  static mach_timebase_info_data_t tb;
  if (!tb.denom) mach_timebase_info(&tb);
  return (double)(mach_absolute_time() - t0) * tb.numer / tb.denom / 1e6;
}

// --------------------------------------------------------- DFR / IOKit I/O --

static long long displayState(void) {
  return ((long long (*)(id, SEL))objc_msgSend)(gClient, @selector(displayState));
}

// CurrentPowerState of the backlight-dfr AppleARMBacklight, or -1 if unknown.
static int dfrPowerState(void) {
  if (!gBacklight) return -1;
  int v = -1;
  CFDictionaryRef pm = IORegistryEntryCreateCFProperty(gBacklight, CFSTR("IOPowerManagement"), kCFAllocatorDefault, 0);
  if (pm) {
    CFNumberRef n = CFDictionaryGetValue(pm, CFSTR("CurrentPowerState"));
    if (n) CFNumberGetValue(n, kCFNumberIntType, &v);
    CFRelease(pm);
  }
  return v;
}

static BOOL isLit(int *power, long long *state) {
  int p = dfrPowerState();
  long long s = displayState();
  if (power) *power = p;
  if (state) *state = s;
  BOOL settling = CFAbsoluteTimeGetCurrent() - gLastApply < SETTLE_SECONDS;
  return s != 1 || (p > 0 && !settling);
}

static void forceOff(void) {
  gLastApply = CFAbsoluteTimeGetCurrent();
  ((BOOL (*)(id, SEL))objc_msgSend)(gClient, @selector(turnOff));
  ((BOOL (*)(id, SEL, long long))objc_msgSend)(gClient, @selector(dimToStep:), 0);
  // Absolute brightness 0, only if this macOS version has it.
  if (class_respondsToSelector(object_getClass(gClient), @selector(setBrightness:))) {
    ((BOOL (*)(id, SEL, float))objc_msgSend)(gClient, @selector(setBrightness:), 0.0f);
  }
}

static void killControlStrip(void) {
  // ControlStrip redraws and can wake the bar. Only called when the bar is still lit.
  CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
  if (now - gLastKill < KILL_MIN_GAP_SECONDS) return;
  gLastKill = now;
  NSTask *t = [[[NSTask alloc] init] autorelease];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/killall"];
  t.arguments = @[ @"ControlStrip" ];
  t.standardOutput = [NSFileHandle fileHandleWithNullDevice];
  t.standardError = [NSFileHandle fileHandleWithNullDevice];
  NSError *err = nil;
  if ([t launchAndReturnError:&err]) logf_("bar still lit: killed ControlStrip");
}

// ------------------------------------------------------------- apply logic --

static void burstStep(int attempt, uint64_t t0);
static void scheduleApply(const char *reason, BOOL force);

static void burstFinish(BOOL ok, int tries, uint64_t t0) {
  gBurstActive = NO;
  gLastBurstFailed = !ok;
  if (ok) {
    logf_("dark after %d %s (%.0f ms)", tries, tries == 1 ? "try" : "tries", msSince(t0));
    gLastLit = 0;
    // Verify the power state really fell once the settle window is over.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((SETTLE_SECONDS + 0.2) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ scheduleApply("settle check", NO); });
  } else {
    logf_("STILL LIT after %d tries; the safety timer will keep trying", tries);
    gLastLit = 1;
  }
  if (gPendingRecheck) {   // something fired while we were busy
    gPendingRecheck = NO;
    if (ok) {
      int p; long long s;
      if (isLit(&p, &s)) {
        scheduleApply("event during burst", NO);
      }
    }
  }
}

static void burstStep(int attempt, uint64_t t0) {
  forceOff();
  if (gSelfTestStart) gSelfTestApplied++;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, BURST_STEP_NS), dispatch_get_main_queue(), ^{
    int p; long long s;
    if (!isLit(&p, &s)) { burstFinish(YES, attempt + 1, t0); return; }
    VLOG("try %d: still lit (power=%d state=%lld)", attempt + 1, p, s);
    if (attempt + 1 >= KILL_AFTER_TRY) killControlStrip();
    if (attempt + 1 >= BURST_TRIES) { burstFinish(NO, attempt + 1, t0); return; }
    burstStep(attempt + 1, t0);
  });
}

// `force` = re-apply even if the bar already reads dark (wake, unlock, login...).
static void scheduleApply(const char *reason, BOOL force) {
  if (gBurstActive) { gPendingRecheck = YES; return; }
  int p; long long s;
  BOOL lit = isLit(&p, &s);
  if (!lit && !force) {
    VLOG("%s: already dark, nothing to do", reason);
    if (gLastLit != 0) { gLastLit = 0; }
    return;
  }
  if (lit && gSelfTestStart && !gSelfTestLitAt) gSelfTestLitAt = mach_absolute_time();
  if (lit) logf_("%s: bar lit (power=%d state=%lld), turning off", reason, p, s);
  else logf_("%s: re-applying off", reason);
  gLastLit = lit ? 1 : 0;
  gBurstActive = YES;
  burstStep(0, mach_absolute_time());
}

// ----------------------------------------------------------- event sources --

static void interestCallback(void *refcon, io_service_t service, natural_t type, void *arg) {
  (void)refcon; (void)service; (void)arg;
  if (type == kIOMessageServiceIsTerminated) {
    logf_("backlight-dfr service went away; waiting for it to return");
    if (gBacklight) { IOObjectRelease(gBacklight); gBacklight = 0; }
    return;
  }
  if (gSelfTestStart) gSelfTestEvents++;
  VLOG("IOKit interest: message 0x%x", type);
  scheduleApply("backlight event", NO);
}

static void attachBacklight(io_iterator_t it) {
  io_service_t s;
  while ((s = IOIteratorNext(it))) {
    io_registry_entry_t parent = 0;
    io_name_t name = {0};
    BOOL isDFR = NO;
    if (IORegistryEntryGetParentEntry(s, kIOServicePlane, &parent) == 0 && parent) {
      IORegistryEntryGetName(parent, name);
      isDFR = strcmp(name, "backlight-dfr") == 0;
      IOObjectRelease(parent);
    }
    if (!isDFR) { IOObjectRelease(s); continue; }
    if (gBacklight) IOObjectRelease(gBacklight);
    gBacklight = s;   // keep our reference
    io_object_t n1 = 0, n2 = 0;
    kern_return_t k1 = IOServiceAddInterestNotification(gPort, s, kIOGeneralInterest, interestCallback, NULL, &n1);
    kern_return_t k2 = IOServiceAddInterestNotification(gPort, s, kIOBusyInterest, interestCallback, NULL, &n2);
    logf_("registered IOKit interest on backlight-dfr (general=%s busy=%s)",
          k1 == KERN_SUCCESS ? "ok" : "failed", k2 == KERN_SUCCESS ? "ok" : "failed");
    scheduleApply("backlight attached", NO);
  }
}

static void matchedCallback(void *refcon, io_iterator_t it) { (void)refcon; attachBacklight(it); }

static void powerCallback(void *refcon, io_service_t service, natural_t type, void *arg) {
  (void)refcon; (void)service;
  switch (type) {
    case kIOMessageCanSystemSleep:
    case kIOMessageSystemWillSleep:
      IOAllowPowerChange(gPowerRoot, (long)arg);
      break;
    case kIOMessageSystemHasPoweredOn:
      scheduleApply("system wake", YES);
      break;
    default: break;
  }
}

static BOOL setupIOKit(void) {
  gPort = IONotificationPortCreate(kIOMainPortDefault);
  if (!gPort) return NO;
  CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(gPort), kCFRunLoopCommonModes);

  io_iterator_t it = 0;
  kern_return_t kr = IOServiceAddMatchingNotification(gPort, kIOFirstMatchNotification,
                                                      IOServiceMatching("AppleARMBacklight"), matchedCallback, NULL, &it);
  if (kr != KERN_SUCCESS) { logf_("IOServiceAddMatchingNotification failed: 0x%x", kr); return NO; }
  attachBacklight(it);   // arms the notification and handles already-present services
  if (!gBacklight) logf_("no backlight-dfr AppleARMBacklight yet (Intel Mac, or no Touch Bar?); relying on other events");

  IONotificationPortRef pport = NULL;
  io_object_t pnote = 0;
  gPowerRoot = IORegisterForSystemPower(NULL, &pport, powerCallback, &pnote);
  if (gPowerRoot) {
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(pport), kCFRunLoopCommonModes);
    logf_("registered for system power notifications");
  } else {
    logf_("IORegisterForSystemPower failed");
  }
  return YES;
}

// ControlStrip is a background-only agent, so NSWorkspace launch notifications
// do not reliably cover it. Watch its pid with a kqueue exit event instead (free
// while idle), and re-attach to the replacement process after it exits.
static pid_t findControlStrip(void) {
  int bytes = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
  if (bytes <= 0) return 0;
  pid_t *pids = malloc((size_t)bytes);
  if (!pids) return 0;
  bytes = proc_listpids(PROC_ALL_PIDS, 0, pids, bytes);
  pid_t found = 0;
  for (int i = 0; i < bytes / (int)sizeof(pid_t) && !found; i++) {
    if (pids[i] <= 0) continue;
    char name[64] = {0};
    if (proc_name(pids[i], name, sizeof name) > 0 && strcmp(name, "ControlStrip") == 0) {
      struct proc_bsdshortinfo info;
      if (proc_pidinfo(pids[i], PROC_PIDT_SHORTBSDINFO, 0, &info, sizeof info) == sizeof info && info.pbsi_uid == getuid())
        found = pids[i];
    }
  }
  free(pids);
  return found;
}

static void watchControlStrip(void) {
  if (gCSWatch) return;
  pid_t pid = findControlStrip();
  if (!pid) return;   // not running right now; the safety timer retries
  dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  if (!src) return;
  gCSWatch = src;
  dispatch_source_set_event_handler(src, ^{
    dispatch_source_cancel(src);
  });
  dispatch_source_set_cancel_handler(src, ^{
    dispatch_release(src);
    gCSWatch = NULL;
    scheduleApply("ControlStrip exited", YES);
    // Its replacement appears a moment later.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      watchControlStrip();
      scheduleApply("ControlStrip restarted", YES);
    });
  });
  dispatch_resume(src);
  VLOG("watching ControlStrip pid %d", pid);
}

static void setupWorkspace(void) {
  NSNotificationCenter *nc = [[NSWorkspace sharedWorkspace] notificationCenter];
  NSOperationQueue *q = [NSOperationQueue mainQueue];
  void (^on)(NSString *, NSString *, BOOL) = ^(NSString *name, NSString *label, BOOL force) {
    [nc addObserverForName:name object:nil queue:q usingBlock:^(NSNotification *n) {
      (void)n;
      scheduleApply(label.UTF8String, force);
    }];
  };
  on(NSWorkspaceDidWakeNotification, @"wake", YES);
  on(NSWorkspaceScreensDidWakeNotification, @"screens woke", YES);
  on(NSWorkspaceSessionDidBecomeActiveNotification, @"session active", YES);

  [nc addObserverForName:NSWorkspaceDidLaunchApplicationNotification object:nil queue:q usingBlock:^(NSNotification *n) {
    NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
    NSString *name = app.localizedName ?: @"";
    NSString *bid = app.bundleIdentifier ?: @"";
    if ([name rangeOfString:@"ControlStrip" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [bid rangeOfString:@"controlstrip" options:NSCaseInsensitiveSearch].location != NSNotFound) {
      scheduleApply("ControlStrip relaunched", YES);
    }
  }];

  // Screen unlock is posted as a distributed notification.
  [[NSDistributedNotificationCenter defaultCenter]
      addObserverForName:@"com.apple.screenIsUnlocked" object:nil queue:q
              usingBlock:^(NSNotification *n) { (void)n; scheduleApply("screen unlocked", YES); }];
  logf_("registered for wake, screen wake, session active and unlock");
  watchControlStrip();
  logf_("%s", gCSWatch ? "watching ControlStrip for exit/relaunch" : "ControlStrip not running; will watch when it appears");
}


static void setupDFRCallback(void) {
  SEL sched = @selector(scheduleWithDispatchQueue:);
  SEL reg = @selector(registerDisplayStateUpdateCallbackWithBlock:);
  if (![gClient respondsToSelector:sched] || ![gClient respondsToSelector:reg]) {
    logf_("DFR display-state callback not available on this macOS; using IOKit events only");
    return;
  }
  ((void (*)(id, SEL, id))objc_msgSend)(gClient, sched, dispatch_get_main_queue());
  // The block's arguments are not documented, so ignore them and re-read the state.
  void (^cb)(void) = ^{
    if (gSelfTestStart) gSelfTestEvents++;
    VLOG("DFR display-state callback (state=%lld)", displayState());
    scheduleApply("display state change", NO);
  };
  BOOL ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(gClient, reg, [[cb copy] autorelease]);
  logf_("registered DFR display-state callback (%s)", ok ? "ok" : "failed");
}

static void setupTimer(void) {
  if (gInterval <= 0) { logf_("safety timer disabled"); return; }
  gTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
  uint64_t iv = (uint64_t)(gInterval * NSEC_PER_SEC);
  dispatch_source_set_timer(gTimer, dispatch_time(DISPATCH_TIME_NOW, iv), iv, iv / 2);  // leeway = 50%
  dispatch_source_set_event_handler(gTimer, ^{
    if (!gCSWatch) watchControlStrip();
    scheduleApply("safety timer", NO);
  });
  dispatch_resume(gTimer);
  logf_("safety timer every %.1f s (coalesced, 50%% leeway)", gInterval);
}

// --------------------------------------------------------------- self-test --
// Wakes the bar from a second DFR client (a stand-in for macOS or another app
// doing it) and checks that the event path turns it off again. The run is
// "inconclusive" if the wake attempt never lit the bar (for example because
// some other agent put it out first), and is retried a few times.

static int gSelfTestAttempt;

static void selfTestFinish(int code, const char *label, const char *why) {
  logf_("SELFTEST %s: %s", label, why);
  exit(code);
}

static void selfTestBegin(void);

static void selfTestPoll(void) {
  if (gSelfTestLitAt && !isLit(NULL, NULL)) {
    char buf[220];
    snprintf(buf, sizeof buf, "event path turned the bar off %.0f ms after it was seen lit (events=%d, off-attempts=%d)",
             msSince(gSelfTestLitAt), gSelfTestEvents, gSelfTestApplied);
    selfTestFinish(0, "PASS", buf);
  }
  if (msSince(gSelfTestStart) > 1500) {
    if (gSelfTestLitAt) selfTestFinish(1, "FAIL", "bar still lit 1.5 s after wake");
    if (gSelfTestAttempt >= 5) selfTestFinish(2, "INCONCLUSIVE", "wake attempts never lit the bar");
    logf_("SELFTEST: attempt %d never lit the bar, retrying", gSelfTestAttempt);
    selfTestBegin();
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ selfTestPoll(); });
}

static void selfTestBegin(void) {
  int p; long long s;
  gSelfTestAttempt++;
  logf_("SELFTEST: attempt %d, waking the bar from a second client", gSelfTestAttempt);
  gSelfTestEvents = gSelfTestApplied = 0;
  gSelfTestLitAt = 0;
  gSelfTestStart = mach_absolute_time();
  id other = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(object_getClass(gClient), @selector(alloc)), @selector(init));
  ((BOOL (*)(id, SEL))objc_msgSend)(other, @selector(initializeHID));
  ((BOOL (*)(id, SEL))objc_msgSend)(other, @selector(turnOn));
  ((BOOL (*)(id, SEL, long long))objc_msgSend)(other, @selector(dimToStep:), 3);
  BOOL lit = isLit(&p, &s);
  logf_("SELFTEST: right after wake attempt power=%d state=%lld lit=%d", p, s, lit);
  selfTestPoll();
}

// -------------------------------------------------------------------- main --

static void usage(void) {
  puts("usage: barless [--foreground] [--verbose] [--interval SECONDS] [--selftest] [--version]\n"
       "  --foreground  also log to stderr (for testing; the LaunchAgent does not use this)\n"
       "  --verbose     log every event, not just state changes\n"
       "  --interval N  safety timer period in seconds, 0 disables (default 2; env BARLESS_INTERVAL)\n"
       "  --selftest    turn the bar on once and check that barless turns it off again, then exit");
}

int main(int argc, char **argv) {
  @autoreleasepool {
    setbuf(stdout, NULL);
    const char *env = getenv("BARLESS_INTERVAL");
    if (env) gInterval = atof(env);
    for (int i = 1; i < argc; i++) {
      if (!strcmp(argv[i], "--foreground") || !strcmp(argv[i], "-f")) gForeground = YES;
      else if (!strcmp(argv[i], "--verbose") || !strcmp(argv[i], "-v")) gVerbose = YES;
      else if (!strcmp(argv[i], "--selftest")) { gSelfTest = YES; gForeground = YES; gVerbose = YES; }
      else if (!strcmp(argv[i], "--interval") && i + 1 < argc) gInterval = atof(argv[++i]);
      else if (!strcmp(argv[i], "--version")) { puts("barless " BARLESS_VERSION); return 0; }
      else { usage(); return strcmp(argv[i], "--help") && strcmp(argv[i], "-h"); }
    }
    if (gInterval < 0) gInterval = 0;
    if (gInterval > 0 && gInterval < 0.5) gInterval = 0.5;

    dlopen("/System/Library/PrivateFrameworks/DFRBrightness.framework/DFRBrightness", RTLD_NOW);
    Class c = objc_getClass("DFRBrightnessClient");
    if (!c) { logf_("no DFRBrightnessClient (private framework missing on this macOS)"); return 1; }
    gClient = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(c, @selector(alloc)), @selector(init));
    ((BOOL (*)(id, SEL))objc_msgSend)(gClient, @selector(initializeHID));

    logf_("barless " BARLESS_VERSION " starting (pid %d)", getpid());
    setupIOKit();
    setupDFRCallback();
    setupWorkspace();
    setupTimer();
    scheduleApply("startup", YES);

    if (gSelfTest) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ selfTestBegin(); });
    }
    [[NSRunLoop mainRunLoop] run];
  }
  return 0;
}
