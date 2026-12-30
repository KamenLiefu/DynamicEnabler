#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>

// 运行在 Apple 签名的 /usr/bin/perl 进程内，因此 macOS 15.4+ 的 MediaRemote
// 限制对它是放行的。整个桥接只读系统媒体状态并发送标准播放命令，不修改系统文件。

typedef void (^InfoBlock)(CFDictionaryRef);
typedef void (^BoolBlock)(Boolean);
typedef void (*SendFn)(int, id);
typedef void (*SeekFn)(double);

static void *mr = NULL;
static SendFn sendFn = NULL;
static SeekFn seekFn = NULL;
static NSString *lastSentArtworkID = nil;

static id infoValue(NSDictionary *d, NSString *shortKey) {
    if (![shortKey length]) return nil;
    NSString *cap = [[[shortKey substringToIndex:1] uppercaseString] stringByAppendingString:[shortKey substringFromIndex:1]];
    NSArray<NSString *> *keys = @[
        [@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:cap],
        [@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:shortKey],
        shortKey,
        cap
    ];
    for (NSString *k in keys) {
        id v = d[k];
        if (v && v != [NSNull null]) return v;
    }
    return nil;
}

static double toDouble(id v) {
    if (!v) return 0;
    if ([v isKindOfClass:[NSNumber class]]) return [v doubleValue];
    if ([v isKindOfClass:[NSString class]]) return [v doubleValue];
    return 0;
}

static NSString *toText(id v) {
    if (!v) return nil;
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [v stringValue];
    if ([v isKindOfClass:[NSURL class]]) return [(NSURL *)v absoluteString];
    return [v description];
}

static NSString *artworkSignature(NSData *data, NSString *identifier) {
    if (!data.length) return @"";
    if (identifier.length) return identifier;
    const unsigned char *bytes = data.bytes;
    NSUInteger n = data.length;
    unsigned long hash = 5381;
    for (NSUInteger i = 0; i < n; i += (n > 512 ? n / 256 : 1)) {
        hash = ((hash << 5) + hash) ^ bytes[i];
    }
    hash ^= bytes[n - 1];
    return [NSString stringWithFormat:@"data-%lu-%lu", (unsigned long)n, hash];
}

void dynamic_island_bridge_main(void) {
    @autoreleasepool {
        mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!mr) {
            printf("{\"error\":\"no_mediaremote\"}\n");
            fflush(stdout);
            return;
        }
        sendFn = (SendFn)dlsym(mr, "MRMediaRemoteSendCommand");
        seekFn = (SeekFn)dlsym(mr, "MRMediaRemoteSetElapsedTime");
        typedef void (*GetInfoFn)(dispatch_queue_t, InfoBlock);
        typedef void (*GetPlayingFn)(dispatch_queue_t, BoolBlock);
        typedef void (*RegisterFn)(dispatch_queue_t);
        GetInfoFn getInfo = (GetInfoFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
        GetPlayingFn getPlaying = (GetPlayingFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        RegisterFn registerFn = (RegisterFn)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
        if (registerFn) {
            registerFn(dispatch_queue_create("local.dynamic-island.mr.notify", DISPATCH_QUEUE_SERIAL));
        }

        dispatch_queue_t infoQueue = dispatch_queue_create("local.dynamic-island.mr.info", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_t playQueue = dispatch_queue_create("local.dynamic-island.mr.play", DISPATCH_QUEUE_SERIAL);
        char line[1024];
        while (fgets(line, sizeof(line), stdin)) {
            @autoreleasepool {
                NSString *cmd = [[NSString stringWithUTF8String:line] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if ([cmd isEqualToString:@"get"]) {
                    NSMutableDictionary *out = [NSMutableDictionary dictionary];
                    if (getInfo) {
                        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                        __block NSDictionary *info = nil;
                        getInfo(infoQueue, ^(CFDictionaryRef dict) {
                            if (dict) info = [(__bridge NSDictionary *)dict copy];
                            dispatch_semaphore_signal(sem);
                        });
                        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
                        if (info && info.count > 0) {
                            id title = infoValue(info, @"title");
                            id artist = infoValue(info, @"artist");
                            id album = infoValue(info, @"album");
                            id duration = infoValue(info, @"duration");
                            id elapsed = infoValue(info, @"elapsedTime");
                            id rate = infoValue(info, @"playbackRate");
                            id artwork = infoValue(info, @"artworkData");
                            id artworkIdent = infoValue(info, @"artworkIdentifier");
                            id asset = infoValue(info, @"assetURL");
                            id bundle = infoValue(info, @"bundleIdentifier");

                            BOOL hasContent = title || artist || album || duration || elapsed || artwork || asset;
                            out[@"hasInfo"] = @(hasContent ? YES : NO);
                            NSString *t = toText(title);
                            if (t) out[@"title"] = t;
                            NSString *ar = toText(artist);
                            if (ar) out[@"artist"] = ar;
                            NSString *al = toText(album);
                            if (al) out[@"album"] = al;
                            if (duration) out[@"duration"] = @(toDouble(duration));
                            if (elapsed) out[@"elapsed"] = @(toDouble(elapsed));
                            if (rate) out[@"rate"] = @(toDouble(rate));
                            NSString *b = toText(bundle);
                            if (b) out[@"bundle"] = b;
                            NSString *a = toText(asset);
                            if (a) out[@"asset"] = a;

                            NSData *artData = [artwork isKindOfClass:[NSData class]] ? (NSData *)artwork : nil;
                            NSString *ident = toText(artworkIdent);
                            NSString *sig = artworkSignature(artData, ident);
                            out[@"artworkID"] = sig;
                            if (!lastSentArtworkID || ![lastSentArtworkID isEqualToString:sig]) {
                                if (artData.length) {
                                    out[@"artwork"] = [artData base64EncodedStringWithOptions:0];
                                } else {
                                    out[@"artwork"] = @"";
                                }
                                lastSentArtworkID = [sig copy];
                            }
                        } else {
                            out[@"hasInfo"] = @NO;
                            out[@"artworkID"] = @"";
                            if (lastSentArtworkID.length) {
                                out[@"artwork"] = @"";
                            }
                            lastSentArtworkID = @"";
                        }
                    } else {
                        out[@"hasInfo"] = @NO;
                        out[@"error"] = @"no_get_info";
                    }

                    BOOL playing = NO;
                    if (getPlaying) {
                        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                        __block BOOL p = NO;
                        getPlaying(playQueue, ^(Boolean value) {
                            p = value ? YES : NO;
                            dispatch_semaphore_signal(sem);
                        });
                        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
                        playing = p;
                    }
                    out[@"playing"] = @(playing ? YES : NO);
                    NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
                    if (json) {
                        fwrite(json.bytes, 1, json.length, stdout);
                    } else {
                        fputs("{\"hasInfo\":false,\"playing\":false}", stdout);
                    }
                    fputc('\n', stdout);
                    fflush(stdout);
                } else if ([cmd hasPrefix:@"cmd "]) {
                    int command = [[cmd substringFromIndex:4] intValue];
                    if (sendFn) sendFn(command, nil);
                    printf("{\"sent\":%d}\n", command);
                    fflush(stdout);
                } else if ([cmd hasPrefix:@"seek "]) {
                    double time = [[cmd substringFromIndex:5] doubleValue];
                    if (seekFn) seekFn(time);
                    printf("{\"seek\":%.3f}\n", time);
                    fflush(stdout);
                } else if ([cmd isEqualToString:@"quit"]) {
                    break;
                }
            }
        }
    }
}
