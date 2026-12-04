#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <unistd.h>
#import <stdio.h>
#import <string.h>

static id gClient;

static void logline(const char *msg) {
  @autoreleasepool {
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/barless.log"];
    FILE *f = fopen([path fileSystemRepresentation], "a");
    if (!f) return;
    fprintf(f, "%s\n", msg);
    fclose(f);
  }
}

static int dfrPowerState(void) {
  io_iterator_t it = 0;
  if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMBacklight"), &it) != 0) return -1;
  int state = -1;
  io_service_t s;
  while ((s = IOIteratorNext(it))) {
    io_registry_entry_t parent = 0;
    io_name_t name = {0};
    if (IORegistryEntryGetParentEntry(s, kIOServicePlane, &parent) == 0 && parent) {
      IORegistryEntryGetName(parent, name);
      if (strcmp(name, "backlight-dfr") == 0) {
        CFDictionaryRef pm = IORegistryEntryCreateCFProperty(s, CFSTR("IOPowerManagement"), kCFAllocatorDefault, 0);
        if (pm) {
          CFNumberRef n = CFDictionaryGetValue(pm, CFSTR("CurrentPowerState"));
          int v = -1;
          if (n) CFNumberGetValue(n, kCFNumberIntType, &v);
          state = v;
          CFRelease(pm);
        }
      }
      IOObjectRelease(parent);
    }
    IOObjectRelease(s);
  }
  IOObjectRelease(it);
  return state;
}

static long long displayState(void) {
  return ((long long (*)(id, SEL))objc_msgSend)(gClient, @selector(displayState));
}

static void forceOff(void) {
  ((BOOL (*)(id, SEL))objc_msgSend)(gClient, @selector(turnOff));
  ((BOOL (*)(id, SEL, long long))objc_msgSend)(gClient, @selector(dimToStep:), 0);
  // Also try absolute brightness 0 if available.
  Class c = object_getClass(gClient);
  if (class_respondsToSelector(c, @selector(setBrightness:))) {
    ((BOOL (*)(id, SEL, float))objc_msgSend)(gClient, @selector(setBrightness:), 0.0f);
  }
}

static void killControlStripIfNeeded(void) {
  // ControlStrip redraws and can wake the Touch Bar; mute it when the bar tries to come back.
  system("/usr/bin/killall ControlStrip >/dev/null 2>&1");
}

int main(void) {
  setbuf(stdout, NULL);
  dlopen("/System/Library/PrivateFrameworks/DFRBrightness.framework/DFRBrightness", RTLD_NOW);
  Class c = objc_getClass("DFRBrightnessClient");
  if (!c) { logline("no DFRBrightnessClient"); return 1; }
  gClient = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(c, @selector(alloc)), @selector(init));
  ((BOOL (*)(id, SEL))objc_msgSend)(gClient, @selector(initializeHID));
  forceOff();
  killControlStripIfNeeded();
  logline("started, forced off (aggressive)");
  int quiet = 0;
  for (;;) {
    forceOff(); // always hold it dark
    int power = dfrPowerState();
    long long st = displayState();
    if (power > 0 || st != 1) {
      char buf[128];
      snprintf(buf, sizeof buf, "reassert power=%d state=%lld", power, st);
      logline(buf);
      killControlStripIfNeeded();
      quiet = 0;
    } else if (++quiet % 600 == 0) {
      // heartbeat about once a minute when stable
      logline("ok dark");
    }
    usleep(50000); // 50ms
  }
}
