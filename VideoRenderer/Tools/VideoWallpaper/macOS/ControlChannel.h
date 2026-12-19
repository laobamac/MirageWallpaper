// ControlChannel — line-oriented JSON control protocol over stdin.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MirageControlChannel : NSObject

- (instancetype)initWithHandler:(void (^)(NSDictionary *command))handler
                          onEOF:(void (^)(void))onEOF NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)start;

@end

NS_ASSUME_NONNULL_END
