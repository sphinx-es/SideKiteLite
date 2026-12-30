#import "ContainerRuntimeBridge.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>

static NSBundle * _Nullable gContainerBundle = nil;
static NSString * _Nullable gContainerDataPath = nil;
static NSString * _Nullable gContainerID = nil;
static NSUserDefaults * _Nullable gContainerDefaults = nil;
static BOOL gHooksInstalled = NO;

#pragma mark - Method Swizzling Helpers

static void SwizzleClassMethod(Class cls, SEL originalSel, SEL swizzledSel) {
    Method orig = class_getClassMethod(cls, originalSel);
    Method swiz = class_getClassMethod(cls, swizzledSel);
    if (orig && swiz) {
        method_exchangeImplementations(orig, swiz);
    }
}

static void SwizzleInstanceMethod(Class cls, SEL originalSel, SEL swizzledSel) {
    Method orig = class_getInstanceMethod(cls, originalSel);
    Method swiz = class_getInstanceMethod(cls, swizzledSel);
    if (orig && swiz) {
        method_exchangeImplementations(orig, swiz);
    }
}

#pragma mark - NSBundle Hook

@interface NSBundle (LiveContainerHook)
@end

@implementation NSBundle (LiveContainerHook)
+ (NSBundle *)lc_mainBundle {
    if (gContainerBundle != nil) {
        return gContainerBundle;
    }
    return [self lc_mainBundle];
}
@end

#pragma mark - NSUserDefaults Hook

@interface NSUserDefaults (LiveContainerHook)
@end

@implementation NSUserDefaults (LiveContainerHook)
+ (NSUserDefaults *)lc_standardUserDefaults {
    if (gContainerDefaults != nil) {
        return gContainerDefaults;
    }
    return [self lc_standardUserDefaults];
}
@end

#pragma mark - NSFileManager Sandbox Redirection Hook

@interface NSFileManager (LiveContainerHook)
@end

@implementation NSFileManager (LiveContainerHook)
- (NSArray<NSURL *> *)lc_URLsForDirectory:(NSSearchPathDirectory)directory inDomains:(NSSearchPathDomainMask)domainMask {
    if (gContainerDataPath != nil && (domainMask & NSUserDomainMask)) {
        NSString *subpath = nil;
        switch (directory) {
            case NSDocumentDirectory:
                subpath = @"Documents";
                break;
            case NSLibraryDirectory:
                subpath = @"Library";
                break;
            case NSCachesDirectory:
                subpath = @"Library/Caches";
                break;
            case NSApplicationSupportDirectory:
                subpath = @"Library/Application Support";
                break;
            default:
                break;
        }
        if (subpath != nil) {
            NSString *fullPath = [gContainerDataPath stringByAppendingPathComponent:subpath];
            [self createDirectoryAtPath:fullPath withIntermediateDirectories:YES attributes:nil error:nil];
            return @[[NSURL fileURLWithPath:fullPath isDirectory:YES]];
        }
    }
    return [self lc_URLsForDirectory:directory inDomains:domainMask];
}
@end

#pragma mark - ContainerRuntimeBridge

@implementation ContainerRuntimeBridge

+ (BOOL)isContainerActive {
    return gContainerBundle != nil;
}

+ (NSString *)activeContainerID {
    return gContainerID;
}

+ (void)installHooksIfNeeded {
    if (gHooksInstalled) { return; }
    gHooksInstalled = YES;

    SwizzleClassMethod([NSBundle class], @selector(mainBundle), @selector(lc_mainBundle));
    SwizzleClassMethod([NSUserDefaults class], @selector(standardUserDefaults), @selector(lc_standardUserDefaults));
    SwizzleInstanceMethod([NSFileManager class], @selector(URLsForDirectory:inDomains:), @selector(lc_URLsForDirectory:inDomains:));
}

+ (BOOL)launchContainerWithAppBundlePath:(NSString *)appBundlePath
                       executableRelPath:(NSString *)executableRelPath
                           dataSandboxPath:(NSString *)dataSandboxPath
                               containerID:(NSString *)containerID
                                     error:(NSError * _Nullable __autoreleasing *)error {
    NSBundle *targetBundle = [NSBundle bundleWithPath:appBundlePath];
    if (!targetBundle) {
        if (error) {
            *error = [NSError errorWithDomain:@"LiveContainer"
                                         code:1001
                                     userInfo:@{NSLocalizedDescriptionKey: @"无法加载容器 .app Bundle"}];
        }
        return NO;
    }

    NSString *execPath = [appBundlePath stringByAppendingPathComponent:executableRelPath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:execPath]) {
        if (error) {
            *error = [NSError errorWithDomain:@"LiveContainer"
                                         code:1002
                                     userInfo:@{NSLocalizedDescriptionKey: @"找不到容器主可执行文件"}];
        }
        return NO;
    }

    // 初始化隔离的沙盒上下文与 UserDefaults Suite
    gContainerID = [containerID copy];
    gContainerDataPath = [dataSandboxPath copy];
    gContainerBundle = targetBundle;
    gContainerDefaults = [[NSUserDefaults alloc] initWithSuiteName:[NSString stringWithFormat:@"livecontainer.%@", containerID]];

    // 写入 HOME / TMPDIR 环境变量隔离 C 层 fopen / getenv 读取
    setenv("HOME", dataSandboxPath.UTF8String, 1);
    NSString *tmpDir = [dataSandboxPath stringByAppendingPathComponent:@"tmp"];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
    setenv("TMPDIR", tmpDir.UTF8String, 1);

    [self installHooksIfNeeded];

    void *handle = dlopen(execPath.UTF8String, RTLD_NOW | RTLD_GLOBAL);
    if (handle == NULL) {
        const char *dlErr = dlerror();
        NSString *errMsg = dlErr ? [NSString stringWithUTF8String:dlErr] : @"dlopen 返回空句柄";
        if (error) {
            *error = [NSError errorWithDomain:@"LiveContainer"
                                         code:1003
                                     userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"加载容器二进制失败（若未开启 JIT 需先签名）：%@", errMsg]}];
        }
        return NO;
    }

    return YES;
}

@end
