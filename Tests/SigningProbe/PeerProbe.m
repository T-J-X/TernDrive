// Disposable user-agent proof of Foundation's message-bound signing checks.
// This executable has no disk-operation or authorization interface.
#import <Foundation/Foundation.h>
#import <unistd.h>

@protocol ProbeProtocol
- (void)ping:(NSString *)nonce reply:(void (^)(NSString *))reply;
@end

@interface ProbeService : NSObject <ProbeProtocol>
@end
@implementation ProbeService
- (void)ping:(NSString *)nonce reply:(void (^)(NSString *))reply {
    reply(nonce.length <= 64 ? nonce : @"invalid");
}
@end

@interface ProbeListener : NSObject <NSXPCListenerDelegate>
@property(nonatomic, copy) NSString *requirement;
@end
@implementation ProbeListener
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    if (connection.effectiveUserIdentifier != getuid()) return NO;
    [connection setCodeSigningRequirement:self.requirement];
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ProbeProtocol)];
    connection.exportedObject = [ProbeService new];
    [connection resume];
    return YES;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 4 || getuid() == 0) return 64;
        NSString *mode = @(argv[1]);
        NSString *service = @(argv[2]);
        NSString *requirement = @(argv[3]);
        if ([mode isEqualToString:@"server"]) {
            fprintf(stderr, "starting listener uid=%u\n", getuid());
            ProbeListener *delegate = [ProbeListener new];
            delegate.requirement = requirement;
            NSXPCListener *listener = [[NSXPCListener alloc] initWithMachServiceName:service];
            listener.delegate = delegate;
            [listener resume];
            fprintf(stderr, "listener resumed\n");
            dispatch_main();
        }
        if (![mode isEqualToString:@"client"]) return 64;
        NSXPCConnection *connection = [[NSXPCConnection alloc] initWithMachServiceName:service options:0];
        [connection setCodeSigningRequirement:requirement];
        connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(ProbeProtocol)];
        connection.invalidationHandler = ^{
            puts("peer rejected");
            exit(2);
        };
        [connection resume];
        NSString *nonce = NSUUID.UUID.UUIDString;
        id<ProbeProtocol> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
            puts("peer rejected");
            exit(2);
        }];
        [proxy ping:nonce reply:^(NSString *value) {
            BOOL matches = [value isEqualToString:nonce];
            puts(matches ? "authenticated reply" : "unexpected reply");
            exit(matches ? 0 : 4);
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            puts("no authenticated reply");
            exit(3);
        });
        dispatch_main();
    }
}
