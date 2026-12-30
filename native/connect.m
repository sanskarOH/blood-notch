// Adds and removes Notch in Claude Code's settings, and in the apps that open at login.
#import "notch.h"
#import <JavaScriptCore/JavaScriptCore.h>
#import <ServiceManagement/ServiceManagement.h>
#import <sys/stat.h>

enum { OFF, CONNECTED, NO_CLAUDE = 2, UNREADABLE, WRONG_PLACE, NOT_SAVED };

// Claude Code writes this file as JavaScript would, so doing the same keeps every other line as it was.
static NSString *const EDIT = @"(function (text, command, add) {"
    "const plain = x => x !== null && typeof x === 'object' && !Array.isArray(x);"
    "const all = text.trim() ? JSON.parse(text) : {};"
    "if (!plain(all) || (all.hooks !== undefined && !plain(all.hooks))) throw 'not settings';"
    "const ours = h => plain(h) && typeof h.command === 'string' && /\\/Contents\\/MacOS\\/notch[\"'] hook\\b/.test(h.command);"
    "const hooks = all.hooks || {};"
    "for (const event of Object.keys(hooks)) {"
    "  if (!Array.isArray(hooks[event])) continue;"
    "  const kept = [];"
    "  let found = false;"
    "  for (const group of hooks[event]) {"
    "    if (!plain(group) || !Array.isArray(group.hooks) || !group.hooks.some(ours)) { kept.push(group); continue; }"
    "    found = true;"
    "    group.hooks = group.hooks.filter(h => !ours(h));"
    "    if (group.hooks.length) kept.push(group);"
    "  }"
    "  if (found && !kept.length && !add) delete hooks[event]; else hooks[event] = kept;"
    "}"
    "if (add) for (const event of ['SessionStart', 'UserPromptSubmit', 'PermissionRequest', 'PostToolUse', 'PostToolUseFailure', 'Stop', 'StopFailure', 'SessionEnd']) {"
    "  if (hooks[event] !== undefined && !Array.isArray(hooks[event])) throw 'not settings';"
    "  (hooks[event] = hooks[event] || []).push({ hooks: [{ type: 'command', command }] });"
    "}"
    "if (Object.keys(hooks).length) all.hooks = hooks; else delete all.hooks;"
    "return JSON.stringify(all, null, 2) + (text.trim() && !text.endsWith('\\n') ? '' : '\\n');"
    "})";

/// What Claude Code runs. It does nothing once the app is gone, so removing Notch breaks nothing.
static NSString *hook_command(NSString *program) {
    NSString *quoted = [NSString stringWithFormat:@"'%@'", [program stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
    return [NSString stringWithFormat:@"if [ -x %@ ]; then %@ hook; fi", quoted, quoted];
}

/// The settings with Notch added or removed, or nil when they are not in a form we understand.
static NSString *edited(NSString *text, NSString *program, BOOL add) {
    // Loaded only now, since it is needed about once.
    [[NSBundle bundleWithPath:@"/System/Library/Frameworks/JavaScriptCore.framework"] load];
    JSContext *js = [NSClassFromString(@"JSContext") new];
    JSValue *out = [[js evaluateScript:EDIT] callWithArguments:@[text, hook_command(program), @(add)]];
    return js && !js.exception && out.isString ? out.toString : nil;
}

static BOOL has_hook(NSDictionary *hooks, NSString *event, NSString *program) {
    NSArray *groups = [hooks isKindOfClass:NSDictionary.class] ? hooks[event] : nil;
    if (![groups isKindOfClass:NSArray.class]) return NO;
    for (NSDictionary *g in groups) {
        NSArray *each = [g isKindOfClass:NSDictionary.class] ? g[@"hooks"] : nil;
        if ([each isKindOfClass:NSArray.class]) for (NSDictionary *h in each) {
            NSString *c = [h isKindOfClass:NSDictionary.class] ? h[@"command"] : nil;
            if (![c isKindOfClass:NSString.class]) continue;
            if ([c isEqualToString:hook_command(program)] || [c isEqualToString:[NSString stringWithFormat:@"\"%@\" hook", program]]) return YES;
        }
    }
    return NO;
}

static int32_t connection(NSString *path, NSString *program) {
    BOOL dir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:path.stringByDeletingLastPathComponent isDirectory:&dir] || !dir) return NO_CLAUDE;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return OFF;
    NSDictionary *all = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![all isKindOfClass:NSDictionary.class]) return UNREADABLE;
    for (NSString *event in @[@"SessionStart", @"UserPromptSubmit", @"PermissionRequest", @"PostToolUse", @"PostToolUseFailure", @"Stop", @"StopFailure", @"SessionEnd"])
        if (!has_hook(all[@"hooks"], event, program)) return OFF;
    return CONNECTED;
}

static int32_t connect_in(NSString *path, NSString *program, BOOL add) {
    int32_t now = connection(path, program);
    if (now == NO_CLAUDE || now == UNREADABLE) return now;
    // macOS runs a new download from a passing folder, and a disk image is ejected.
    if (add && ([program containsString:@"/AppTranslocation/"] || [program hasPrefix:@"/Volumes/"])) return WRONG_PLACE;
    // The file may be a link into someone's dotfiles, so the file it leads to is the one replaced.
    NSString *real = path.stringByResolvingSymlinksInPath;
    NSData *old = [NSData dataWithContentsOfFile:real];
    if (!old && [NSFileManager.defaultManager fileExistsAtPath:real]) return UNREADABLE;
    NSString *text = [[NSString alloc] initWithData:old ?: NSData.data encoding:NSUTF8StringEncoding];
    NSString *next = text ? edited(text, program, add) : nil;
    if (!next) return UNREADABLE;
    struct stat was;
    mode_t mode = stat(real.fileSystemRepresentation, &was) == 0 ? was.st_mode & 0777 : 0600;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (old) {
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.dateFormat = @"yyyyMMdd-HHmmss-SSS";
        NSString *backup = [real stringByAppendingFormat:@".before-notch-%@", [f stringFromDate:NSDate.date]];
        if (![fm createFileAtPath:backup contents:old attributes:@{NSFilePosixPermissions: @(mode)}]) return NOT_SAVED;
    }
    NSString *fresh = [real stringByAppendingString:@".notch-new"];
    BOOL ok = [fm createFileAtPath:fresh contents:[next dataUsingEncoding:NSUTF8StringEncoding] attributes:@{NSFilePosixPermissions: @(mode)}];
    // Someone else saved in the meantime: leave theirs.
    NSData *still = [NSData dataWithContentsOfFile:real];
    ok = ok && (old ? [old isEqual:still] : !still) && rename(fresh.fileSystemRepresentation, real.fileSystemRepresentation) == 0;
    if (!ok) { [fm removeItemAtPath:fresh error:nil]; return NOT_SAVED; }
    return connection(path, program);
}

/// `act`: 0 only looks, 1 connects, 2 disconnects. Returns how things stand, in the order of the enum above.
int32_t notch_connect(uint32_t act) {
    NSString *path = [@(getenv("HOME") ?: "/") stringByAppendingPathComponent:@".claude/settings.json"];
    NSString *program = NSBundle.mainBundle.executablePath;
    return act ? connect_in(path, program, act == 1) : connection(path, program);
}

/// Whether Notch opens at login. `act`: 0 only looks, 1 turns it on, 2 off.
int32_t notch_login(uint32_t act) {
    SMAppService *app = SMAppService.mainAppService;
    if (act == 1) {
        [app registerAndReturnError:nil];
        if (app.status == SMAppServiceStatusRequiresApproval) [SMAppService openSystemSettingsLoginItems];
    } else if (act == 2) [app unregisterAndReturnError:nil];
    return app.status == SMAppServiceStatusEnabled;
}
