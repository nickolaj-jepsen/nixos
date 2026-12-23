// Quits a Dock app once its last window has closed, as on Linux.
//
// The window server says which Spaces a window is on. An open window is on one, also
// when it is minimised, hidden or on a Space that isn't showing; a closed window whose
// surface lives on is on none. So each check asks afresh; all it remembers is that an
// app had a window, and which windows were ordinary ones before being floated on top.
// It needs no Accessibility or other permission.
//
// SLSCopySpacesForWindows is private, so a macOS update may break it: when it answers
// nothing for the windows now on screen, no app is quit.
#import <AppKit/AppKit.h>
#import <dlfcn.h>

typedef int (*ConnectionFn)(void);
typedef CFArrayRef (*SpacesFn)(int connection, int mask, CFArrayRef windows);

static const int kAllSpaces = 7;
static const int kChecksBeforeQuit = 2; // a replacement window may be on its way

static ConnectionFn mainConnection;
static SpacesFn copySpaces;

@interface Seen : NSObject
@property BOOL hadWindow;
@property int checksWithout;
@end
@implementation Seen
@end

static void say(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void say(NSString *format, ...) {
  va_list args;
  va_start(args, format);
  NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  static NSDateFormatter *stamp;
  if (!stamp) {
    stamp = [NSDateFormatter new];
    stamp.dateFormat = @"yyyy-MM-dd HH:mm:ss";
  }
  printf("%s %s\n", [stamp stringFromDate:NSDate.date].UTF8String, line.UTF8String);
  fflush(stdout);
}

static BOOL onASpace(NSArray<NSNumber *> *windows) {
  if (windows.count == 0) return NO;
  NSArray *spaces = CFBridgingRelease(copySpaces(mainConnection(), kAllSpaces, (__bridge CFArrayRef)windows));
  return spaces.count > 0;
}

static BOOL sessionShowing(void) {
  NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
  return [session[(__bridge NSString *)kCGSessionOnConsoleKey] boolValue] && ![session[@"CGSSessionScreenIsLocked"] boolValue];
}

// pid -> the ids of its ordinary windows, or nil when the window server can't be trusted.
// Ordinary ones are at layer 0, or were: "Float on Top" raises a window that is still open.
// Ones raised from the start are palettes and overlays, which don't keep an app open.
static NSDictionary<NSNumber *, NSArray<NSNumber *> *> *windowsByApp(void) {
  NSArray<NSDictionary *> *all = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID));
  NSMutableArray *onScreen = [NSMutableArray new];
  NSMutableDictionary *byApp = [NSMutableDictionary new];
  static NSSet<NSNumber *> *wasOrdinary;
  NSMutableSet<NSNumber *> *ordinary = [NSMutableSet new];
  for (NSDictionary *window in all) {
    NSNumber *number = window[(__bridge NSString *)kCGWindowNumber];
    if ([window[(__bridge NSString *)kCGWindowIsOnscreen] boolValue]) [onScreen addObject:number];
    if ([window[(__bridge NSString *)kCGWindowLayer] intValue] != 0 && ![wasOrdinary containsObject:number]) continue;
    [ordinary addObject:number];
    NSNumber *pid = window[(__bridge NSString *)kCGWindowOwnerPID];
    if (!byApp[pid]) byApp[pid] = [NSMutableArray new];
    [byApp[pid] addObject:number];
  }
  wasOrdinary = ordinary;
  return onASpace(onScreen) ? byApp : nil;
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    BOOL status = NO, dryRun = NO;
    NSTimeInterval interval = 2, startup = 20;
    NSString *only = nil;
    NSMutableSet<NSString *> *keep = [NSMutableSet new];
    for (int i = 1; i < argc; i++) {
      NSString *arg = @(argv[i]);
      if ([arg isEqualToString:@"--status"]) status = YES;
      else if ([arg isEqualToString:@"--dry-run"]) dryRun = YES;
      else if ([arg isEqualToString:@"--interval"] && i + 1 < argc) interval = atof(argv[++i]);
      else if ([arg isEqualToString:@"--startup"] && i + 1 < argc) startup = atof(argv[++i]);
      else if ([arg isEqualToString:@"--only"] && i + 1 < argc) only = @(argv[++i]);
      else if ([arg hasPrefix:@"-"] || arg.length == 0) {
        fprintf(stderr, "usage: quit-on-last-window [--status] [--dry-run] [--interval SECONDS] [--startup SECONDS]\n"
                        "                           [--only BUNDLE-ID-PREFIX] [BUNDLE-ID-TO-KEEP...]\n");
        return 2;
      } else [keep addObject:arg];
    }
    if (interval <= 0) interval = 2;

    void *skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    if (skyLight) {
      mainConnection = (ConnectionFn)dlsym(skyLight, "SLSMainConnectionID");
      copySpaces = (SpacesFn)dlsym(skyLight, "SLSCopySpacesForWindows");
    }
    if (!mainConnection || !copySpaces) {
      fprintf(stderr, "this macOS no longer has SLSCopySpacesForWindows; no app will be quit\n");
      return 1;
    }

    if (status) {
      NSDictionary *byApp = windowsByApp();
      if (!byApp) {
        fprintf(stderr, "the window server reports no Space for the windows on screen; no app would be quit\n");
        return 1;
      }
      for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
        NSString *app_id = app.bundleIdentifier ?: @"(no bundle id)";
        printf("%-40s %-10s %s\n", app_id.UTF8String, onASpace(byApp[@(app.processIdentifier)]) ? "open" : "windowless",
               [keep containsObject:app_id] ? "kept" : "");
      }
      return 0;
    }

    NSMutableDictionary<NSNumber *, Seen *> *seen = [NSMutableDictionary new];
    __block BOOL trusted = YES;
    NSTimer *checks = [NSTimer scheduledTimerWithTimeInterval:interval repeats:YES block:^(NSTimer *timer) {
      // Checks without a window must be consecutive ones we could rely on.
      NSDictionary *byApp = sessionShowing() ? windowsByApp() : nil;
      if (!byApp) {
        if (trusted && sessionShowing()) say(@"no answer from the window server; quitting nothing until there is one");
        trusted = !sessionShowing();
        for (Seen *state in seen.allValues) state.checksWithout = 0;
        return;
      }
      trusted = YES;

      NSMutableSet *running = [NSMutableSet new];
      for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *app_id = app.bundleIdentifier;
        if (app.activationPolicy != NSApplicationActivationPolicyRegular || !app_id || [keep containsObject:app_id]) continue;
        if (only && ![app_id hasPrefix:only]) continue;
        NSNumber *pid = @(app.processIdentifier);
        [running addObject:pid];
        Seen *state = seen[pid];
        if (!state) state = seen[pid] = [Seen new];

        if (onASpace(byApp[pid])) {
          state.hadWindow = YES;
          state.checksWithout = 0;
          continue;
        }
        // A splash screen closing is not the user closing the app.
        BOOL starting = app.launchDate && -app.launchDate.timeIntervalSinceNow < startup;
        if (!state.hadWindow || starting || ++state.checksWithout < kChecksBeforeQuit) continue;
        // Asked once: an app that declines is left alone until it has had a window again.
        state.hadWindow = NO;
        state.checksWithout = 0;
        if (dryRun) say(@"would quit %@", app_id);
        else say(@"%@ %@", [app terminate] ? @"asked to quit:" : @"could not ask to quit:", app_id);
      }
      for (NSNumber *pid in seen.allKeys)
        if (![running containsObject:pid]) [seen removeObjectForKey:pid];
    }];
    checks.tolerance = interval / 4; // lets macOS batch the wakeups
    say(@"started, keeping %lu apps", (unsigned long)keep.count);
    [NSRunLoop.mainRunLoop run];
  }
  return 0;
}
