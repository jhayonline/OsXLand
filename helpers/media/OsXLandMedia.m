#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <unistd.h>

typedef void (*MRGetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetPlaying)(dispatch_queue_t, void (^)(BOOL));
typedef void (*MRGetClient)(dispatch_queue_t, void (^)(id));
typedef NSString *(*MRClientString)(id);
typedef void (*MRRegister)(dispatch_queue_t);
typedef Boolean (*MRSendCommand)(int, NSDictionary *);
typedef void (*MRSetElapsed)(double);

static MRGetInfo getInfo;
static MRGetPlaying getPlaying;
static MRGetClient getClient;
static MRClientString clientBundle;
static MRClientString clientParent;
static MRSendCommand sendCommand;
static MRSetElapsed setElapsed;
static NSString *seekOption;
static NSString *lastArtwork;
static BOOL emitQueued;
static dispatch_source_t commandSource;

enum {
    CommandPlay = 0,
    CommandPause = 1,
    CommandToggle = 2,
    CommandNext = 4,
    CommandPrevious = 5,
    CommandSeek = 24,
};

static void writeLine(NSDictionary *object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data) return;
    NSMutableData *line = [data mutableCopy];
    [line appendBytes:"\n" length:1];
    const uint8_t *bytes = line.bytes;
    size_t left = line.length;
    while (left > 0) {
        ssize_t n = write(STDOUT_FILENO, bytes, left);
        if (n <= 0) exit(0);
        bytes += n;
        left -= (size_t)n;
    }
}

static void put(NSMutableDictionary *out, NSString *key, id value) {
    if (value && value != [NSNull null]) out[key] = value;
}

static void emit(void) {
    getInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        getPlaying(dispatch_get_main_queue(), ^(BOOL playing) {
            getClient(dispatch_get_main_queue(), ^(id client) {
                NSMutableDictionary *out = [NSMutableDictionary dictionary];
                out[@"playing"] = @(playing);
                if (client) {
                    put(out, @"bundle", clientBundle(client));
                    if (clientParent) put(out, @"parent", clientParent(client));
                }
                if (info.count == 0) {
                    out[@"empty"] = @YES;
                    writeLine(out);
                    return;
                }
                put(out, @"title", info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
                put(out, @"artist", info[@"kMRMediaRemoteNowPlayingInfoArtist"]);
                put(out, @"album", info[@"kMRMediaRemoteNowPlayingInfoAlbum"]);
                put(out, @"duration", info[@"kMRMediaRemoteNowPlayingInfoDuration"]);
                put(out, @"elapsed", info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
                put(out, @"rate", info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
                NSDate *stamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                if ([stamp isKindOfClass:[NSDate class]]) out[@"timestamp"] = @(stamp.timeIntervalSince1970);
                NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                NSString *artID = [info[@"kMRMediaRemoteNowPlayingInfoArtworkIdentifier"] description];
                if (!artID && art) artID = [NSString stringWithFormat:@"%lu-%lu", (unsigned long)art.length, (unsigned long)art.hash];
                if (artID) {
                    out[@"artworkID"] = artID;
                    if (art && ![artID isEqualToString:lastArtwork]) {
                        out[@"artwork"] = [art base64EncodedStringWithOptions:0];
                        lastArtwork = artID;
                    }
                }
                writeLine(out);
            });
        });
    });
}

static void scheduleEmit(void) {
    if (emitQueued) return;
    emitQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        emitQueued = NO;
        emit();
    });
}

static void seekTo(double position) {
    if (position < 0) position = 0;
    BOOL sent = NO;
    if (seekOption) sent = sendCommand(CommandSeek, @{ seekOption: @(position) });
    if (!sent) setElapsed(position);
}

static void handle(NSString *line) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    NSString *verb = parts.firstObject;
    if ([verb isEqualToString:@"play"]) sendCommand(CommandPlay, nil);
    else if ([verb isEqualToString:@"pause"]) sendCommand(CommandPause, nil);
    else if ([verb isEqualToString:@"toggle"]) sendCommand(CommandToggle, nil);
    else if ([verb isEqualToString:@"next"]) sendCommand(CommandNext, nil);
    else if ([verb isEqualToString:@"previous"]) sendCommand(CommandPrevious, nil);
    else if ([verb isEqualToString:@"seek"] && parts.count > 1) seekTo(parts[1].doubleValue);
    else if ([verb isEqualToString:@"refresh"]) {
        lastArtwork = nil;
    } else return;
    scheduleEmit();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ scheduleEmit(); });
}

static void readCommands(void) {
    static NSMutableData *pending;
    pending = [NSMutableData data];
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^{
        char buffer[1024];
        ssize_t n = read(STDIN_FILENO, buffer, sizeof buffer);
        if (n <= 0) exit(0);
        [pending appendBytes:buffer length:(NSUInteger)n];
        while (YES) {
            NSRange newline = [pending rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, pending.length)];
            if (newline.location == NSNotFound) break;
            NSData *chunk = [pending subdataWithRange:NSMakeRange(0, newline.location)];
            [pending replaceBytesInRange:NSMakeRange(0, newline.location + 1) withBytes:NULL length:0];
            NSString *line = [[NSString alloc] initWithData:chunk encoding:NSUTF8StringEncoding];
            if (line.length) handle(line);
        }
    });
    dispatch_resume(source);
    commandSource = source;
}

static void observe(void *handle, const char *symbol) {
    NSString *__strong *name = (NSString *__strong *)dlsym(handle, symbol);
    NSString *value = name ? *name : [NSString stringWithUTF8String:symbol];
    [[NSNotificationCenter defaultCenter] addObserverForName:value object:nil queue:nil
                                                  usingBlock:^(NSNotification *note) { scheduleEmit(); }];
}

void osxland_media_run(void *unusedA, void *unusedB) {
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) {
        writeLine(@{ @"error": @"MediaRemote could not be loaded" });
        exit(1);
    }
    getInfo = (MRGetInfo)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = (MRGetPlaying)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getClient = (MRGetClient)dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
    clientBundle = (MRClientString)dlsym(mr, "MRNowPlayingClientGetBundleIdentifier");
    clientParent = (MRClientString)dlsym(mr, "MRNowPlayingClientGetParentAppBundleIdentifier");
    sendCommand = (MRSendCommand)dlsym(mr, "MRMediaRemoteSendCommand");
    setElapsed = (MRSetElapsed)dlsym(mr, "MRMediaRemoteSetElapsedTime");
    MRRegister registerForNotifications = (MRRegister)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    NSString *__strong *option = (NSString *__strong *)dlsym(mr, "kMRMediaRemoteOptionPlaybackPosition");
    seekOption = option ? *option : nil;
    if (!getInfo || !getPlaying || !getClient || !clientBundle || !sendCommand || !setElapsed || !registerForNotifications) {
        writeLine(@{ @"error": @"MediaRemote is missing a function" });
        exit(1);
    }
    registerForNotifications(dispatch_get_main_queue());
    observe(mr, "kMRMediaRemoteNowPlayingInfoDidChangeNotification");
    observe(mr, "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification");
    observe(mr, "kMRMediaRemoteNowPlayingApplicationDidChangeNotification");
    readCommands();
    writeLine(@{ @"ready": @YES });
    emit();
    CFRunLoopRun();
}
