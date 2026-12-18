// macOS test host only. XCTest detaches its keyboard after each typeKey, so
// iPadOS can drop list focus between two arrows. Use Simulator's own keyboard
// on the selected simulator. No keyboard events go to the Mac desktop.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <unistd.h>

// These interfaces are internal to Xcode 27. Fail the setup if they change.
@interface NSObject (SimulatorKeyboard)
+ (id)sharedServiceContextForDeveloperDir:(NSString *)dir error:(NSError **)error;
- (id)defaultDeviceSetWithError:(NSError **)error;
- (NSDictionary *)devicesByUDID;
- (BOOL)setHardwareKeyboardEnabled:(BOOL)enabled keyboardType:(uint8_t)type error:(NSError **)error;
- (id)initWithDevice:(id)device error:(NSError **)error;
- (void)sendWithMessage:(void *)message freeWhenDone:(BOOL)release
        completionQueue:(dispatch_queue_t)queue completion:(void (^)(NSError *))callback;
@end

typedef void *(*KeyboardMessage)(uint32_t usage, uint32_t operation);

static int fail(NSString *reason) {
    NSLog(@"iPad keyboard: %@", reason);
    return 1;
}

static BOOL press(id client, KeyboardMessage message, uint32_t usage) {
    // One key down and one key up. Acknowledge only after both have been sent.
    for (int operation = 1; operation <= 2; ++operation) {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSError *failure = nil;
        void *event = message(usage, operation);
        if (!event) return NO;
        [client sendWithMessage:event freeWhenDone:YES completionQueue:dispatch_get_global_queue(0, 0)
                     completion:^(NSError *error) {
                         failure = error;
                         dispatch_semaphore_signal(done);
                     }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC))) return NO;
        if (failure) {
            NSLog(@"%@", failure);
            return NO;
        }
        usleep(50000);
    }
    return YES;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 4) return fail(@"Expected developer directory, simulator UDID and request directory");
        NSString *dir = @(argv[1]);
        NSUUID *udid = [[NSUUID alloc] initWithUUIDString:@(argv[2])];
        NSString *kitPath = [dir.stringByDeletingLastPathComponent
            stringByAppendingPathComponent:@"SharedFrameworks/SimulatorKit.framework/SimulatorKit"];
        if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW))
            return fail(@(dlerror()));
        void *kit = dlopen(kitPath.fileSystemRepresentation, RTLD_NOW);
        if (!kit) return fail(@(dlerror()));
        KeyboardMessage message = dlsym(kit, "IndigoHIDMessageForKeyboardArbitrary");
        Class service = NSClassFromString(@"SimServiceContext");
        Class clientClass = NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient");
        if (!udid || !message || ![service respondsToSelector:@selector(sharedServiceContextForDeveloperDir:error:)]
            || ![clientClass instancesRespondToSelector:@selector(initWithDevice:error:)]
            || ![clientClass instancesRespondToSelector:@selector(sendWithMessage:freeWhenDone:completionQueue:completion:)])
            return fail(@"Invalid simulator or incompatible Xcode keyboard interface");
        NSError *error = nil;
        id context = [service sharedServiceContextForDeveloperDir:dir error:&error];
        id device = [[context defaultDeviceSetWithError:&error] devicesByUDID][udid];
        if (![device respondsToSelector:@selector(setHardwareKeyboardEnabled:keyboardType:error:)])
            return fail(error.localizedDescription ?: @"Simulator unavailable");
        NSLog(@"iPad keyboard ready on %@", udid);

        // USB keyboard usages. Accept only the six navigation keys used by the tests.
        NSDictionary *keys = @{@"down": @81, @"up": @82, @"right": @79, @"left": @80, @"space": @44, @"escape": @41};
        NSString *folder = @(argv[3]);
        NSString *file = [folder stringByAppendingPathComponent:@"key"];
        if (![[NSData data] writeToFile:[folder stringByAppendingPathComponent:@"ready"] atomically:YES])
            return fail(@"Cannot signal readiness");
        pid_t parent = getppid();
        while (getppid() == parent && access(folder.fileSystemRepresentation, F_OK) == 0) @autoreleasepool {
            if (access(file.fileSystemRepresentation, F_OK)) {
                usleep(20000);
                continue;
            }
            NSString *key = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:&error];
            NSNumber *usage = key ? keys[key] : nil;
            if (!usage) return fail(@"Invalid key request");
            // XCTest can have detached the keyboard during the preceding text edit.
            if (![device setHardwareKeyboardEnabled:YES keyboardType:40 error:&error])
                return fail(error.localizedDescription ?: @"Cannot connect keyboard");
            // Bind after XCTest has configured the simulator keyboard. A client
            // opened before xcodebuild can predate the current input session.
            id client = [[clientClass alloc] initWithDevice:device error:&error];
            if (!client) return fail(error.localizedDescription ?: @"Cannot open simulator input");
            // Prime the connection with unmodified left Shift, like typeShortcut.
            // Never resend the navigation key, even if the UI does not respond.
            if (!press(client, message, 225)) return fail(@"Cannot prime simulator input");
            NSLog(@"Sending %@ on %@", key, udid);
            if (!press(client, message, usage.unsignedIntValue) || unlink(file.fileSystemRepresentation))
                return fail([@"Cannot deliver " stringByAppendingString:key]);
        }
    }
}
