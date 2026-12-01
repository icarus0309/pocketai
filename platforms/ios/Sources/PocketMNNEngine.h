#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Invoke generate/unload only on the host's serial inference queue.
// Cancellation is atomic and may be requested from the main/UI thread.
@interface PocketMNNEngine : NSObject
- (void)resetCancellation;
- (void)cancel;
- (void)unload;
- (nullable NSDictionary<NSString *, id> *)generate:(NSDictionary<NSString *, id> *)request
                                             error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
