#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// LiveContainer 运行时桥接层：负责沙盒重定向、Bundle 劫持与 dlopen 加载
@interface ContainerRuntimeBridge : NSObject

@property (class, nonatomic, readonly) BOOL isContainerActive;
@property (class, nonatomic, readonly, nullable) NSString *activeContainerID;

/// 激活容器上下文并加载已转换为 MH_DYLIB 的目标二进制
+ (BOOL)launchContainerWithAppBundlePath:(NSString *)appBundlePath
                       executableRelPath:(NSString *)executableRelPath
                           dataSandboxPath:(NSString *)dataSandboxPath
                               containerID:(NSString *)containerID
                                     error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
