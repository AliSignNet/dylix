// SPDX-License-Identifier: GPL-3.0-or-later
#import "AppPackage.h"
#import "../Vendor/libarchive-headers/archive.h"
#import "../Vendor/libarchive-headers/archive_entry.h"

static NSError *IPAFailure(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"Dylix.AppPackage" code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

static void IPALog(FILE *log, NSString *message) {
    if (!log) return;
    fprintf(log, "%s\n", message.UTF8String);
    fflush(log);
}

static BOOL TMCValidBundleIdentifier(NSString *value) {
    if (![value isKindOfClass:NSString.class] || !value.length) return NO;
    if ([value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 155 || ![value containsString:@"."]) return NO;
    NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9][A-Za-z0-9.-]*$" options:0 error:nil];
    return [pattern numberOfMatchesInString:value options:0 range:NSMakeRange(0, value.length)] == 1;
}

static NSString *TMCLowerASCII(NSString *value) {
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) [result appendFormat:@"%C", c];
    }
    return result.lowercaseString;
}

static NSString *TMCExecutableName(NSString *value, NSString *fallback) {
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-') [result appendFormat:@"%C", c];
    }
    NSString *name = result.length > 60 ? [result substringToIndex:60] : result;
    return name.length ? name : fallback;
}

static NSString *TMCVersionText(id value) {
    NSString *text = [value isKindOfClass:NSString.class] ? value : nil;
    NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"^[0-9]+(\\.[0-9]+){0,2}$" options:0 error:nil];
    return text && [pattern numberOfMatchesInString:text options:0 range:NSMakeRange(0, text.length)] == 1 ? text : @"1.0.0";
}

static NSString *TMCBuildNumber(id value) {
    NSString *text = [value isKindOfClass:NSString.class] ? value : nil;
    NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"^[0-9]{1,6}$" options:0 error:nil];
    return text && [pattern numberOfMatchesInString:text options:0 range:NSMakeRange(0, text.length)] == 1 ? text : @"1";
}

NSString *TMCOutputKindForConfig(NSDictionary *config) {
    id value = [config isKindOfClass:NSDictionary.class] ? config[@"outputKind"] : nil;
    return [@[@"dylib", @"executable", @"app"] containsObject:value] ? value : @"dylib";
}

NSDictionary *TMCAppBundleMetadata(NSDictionary *config, NSString *product, NSString *minimumOS) {
    NSString *name = [product isKindOfClass:NSString.class] && product.length ? product : @"App";
    NSString *executable = TMCExecutableName([config[@"appExecutable"] isKindOfClass:NSString.class] ? config[@"appExecutable"] : nil,
                                             TMCExecutableName(name, @"App"));
    NSString *identifier = [config[@"appBundleIdentifier"] isKindOfClass:NSString.class] ? config[@"appBundleIdentifier"] : nil;
    if (!TMCValidBundleIdentifier(identifier)) {
        NSString *component = TMCLowerASCII(name);
        identifier = [@"com.example." stringByAppendingString:component.length ? component : @"app"];
    }
    // The bundle identifier is a byte budget, not a character budget.
    while ([identifier lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 155) identifier = [identifier substringToIndex:identifier.length - 1];
    while (identifier.length && ([identifier hasSuffix:@"."] || [identifier hasSuffix:@"-"])) identifier = [identifier substringToIndex:identifier.length - 1];
    NSString *display = [config[@"appDisplayName"] isKindOfClass:NSString.class] && [config[@"appDisplayName"] length] ? config[@"appDisplayName"] : name;
    if (display.length > 64) display = [display substringToIndex:64];
    NSString *minimum = [minimumOS isKindOfClass:NSString.class] && minimumOS.length ? minimumOS : @"15.0";
    return @{@"bundleID": identifier, @"displayName": display, @"executable": executable,
             @"version": TMCVersionText(config[@"appVersion"]), @"build": TMCBuildNumber(config[@"appBuildNumber"]),
             @"minimumOS": minimum};
}

// Bundle files must not be group/world writable, and only the main image is
// executable; re-signing tools rely on these bits when rebuilding the archive.
static void TMCApplyBundlePermissions(NSString *root, NSString *executable) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSDirectoryEnumerator *enumerator = [manager enumeratorAtPath:root];
    for (NSString *relative in enumerator) {
        NSString *full = [root stringByAppendingPathComponent:relative];
        NSString *type = [manager attributesOfItemAtPath:full error:nil][NSFileType];
        if ([type isEqual:NSFileTypeSymbolicLink]) { [enumerator skipDescendants]; continue; }
        if ([type isEqual:NSFileTypeDirectory]) [manager setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:full error:nil];
        else if ([type isEqual:NSFileTypeRegular]) [manager setAttributes:@{NSFilePosixPermissions: [relative isEqual:executable] ? @0755 : @0644} ofItemAtPath:full error:nil];
    }
}

BOOL TMCAssembleAppBundle(NSString *build, NSString *stagedExecutable, NSDictionary *metadata,
                          NSDictionary *config, NSString *projectRoot, NSString **appPath,
                          FILE *log, NSError **error) {
    if (appPath) *appPath = nil;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *executable = metadata[@"executable"];
    if (![executable isKindOfClass:NSString.class] || !executable.length || !TMCValidBundleIdentifier(metadata[@"bundleID"])) {
        if (error) *error = IPAFailure(1, @"App 元数据无效：需要合法的 Bundle ID 与可执行文件名");
        return NO;
    }
    NSString *bundle = [build stringByAppendingPathComponent:[executable stringByAppendingPathExtension:@"app"]];
    [manager removeItemAtPath:bundle error:nil];
    if (![manager createDirectoryAtPath:bundle withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0755} error:error]) return NO;
    NSString *destination = [bundle stringByAppendingPathComponent:executable];
    NSError *moveError = nil;
    if (![manager moveItemAtPath:stagedExecutable toPath:destination error:&moveError]) {
        if (![manager copyItemAtPath:stagedExecutable toPath:destination error:&moveError]) {
            [manager removeItemAtPath:bundle error:nil];
            if (error) *error = moveError ?: IPAFailure(2, @"无法把主程序移入 App 包");
            return NO;
        }
        [manager removeItemAtPath:stagedExecutable error:nil];
    }
    [manager setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:destination error:nil];

    NSDictionary *plist = @{
        @"CFBundleDevelopmentRegion": @"en",
        @"CFBundleExecutable": executable,
        @"CFBundleIdentifier": metadata[@"bundleID"],
        @"CFBundleInfoDictionaryVersion": @"6.0",
        @"CFBundleName": metadata[@"displayName"],
        @"CFBundleDisplayName": metadata[@"displayName"],
        @"CFBundlePackageType": @"APPL",
        @"CFBundleShortVersionString": metadata[@"version"],
        @"CFBundleVersion": metadata[@"build"],
        @"CFBundleSupportedPlatforms": @[@"iPhoneOS"],
        @"MinimumOSVersion": metadata[@"minimumOS"],
        @"UIDeviceFamily": @[@1, @2],
        @"LSRequiresIPhoneOS": @YES,
        @"DTPlatformName": @"iphoneos"
    };
    NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListXMLFormat_v1_0 options:0 error:error];
    if (!plistData || ![plistData writeToFile:[bundle stringByAppendingPathComponent:@"Info.plist"] options:NSDataWritingAtomic error:error]) {
        [manager removeItemAtPath:bundle error:nil];
        return NO;
    }

    NSArray *resources = [config[@"appResources"] isKindOfClass:NSArray.class] ? config[@"appResources"] : @[];
    NSString *base = projectRoot.stringByStandardizingPath;
    for (id entry in resources) {
        if (![entry isKindOfClass:NSString.class] || [(NSString *)entry length] == 0 || [entry isAbsolutePath]) {
            if (error) *error = IPAFailure(3, @"appResources 需要工程内的相对路径");
            [manager removeItemAtPath:bundle error:nil];
            return NO;
        }
        NSString *relative = [entry stringByStandardizingPath];
        if ([relative isEqual:@"."] || [relative hasPrefix:@".."] || [relative containsString:@"/../"]) {
            if (error) *error = IPAFailure(4, [@"appResources 路径越界：" stringByAppendingString:entry]);
            [manager removeItemAtPath:bundle error:nil];
            return NO;
        }
        NSString *source = [projectRoot stringByAppendingPathComponent:relative].stringByStandardizingPath;
        if (![source hasPrefix:[base stringByAppendingString:@"/"]]) {
            if (error) *error = IPAFailure(4, [@"appResources 路径越界：" stringByAppendingString:entry]);
            [manager removeItemAtPath:bundle error:nil];
            return NO;
        }
        BOOL directory = NO;
        if (![manager fileExistsAtPath:source isDirectory:&directory]) {
            if (error) *error = IPAFailure(5, [@"appResources 资源不存在：" stringByAppendingString:entry]);
            [manager removeItemAtPath:bundle error:nil];
            return NO;
        }
        NSString *target = [bundle stringByAppendingPathComponent:relative];
        if (![manager createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0755} error:error] ||
            ![manager copyItemAtPath:source toPath:target error:error]) {
            [manager removeItemAtPath:bundle error:nil];
            return NO;
        }
    }
    TMCApplyBundlePermissions(bundle, executable);
    IPALog(log, [NSString stringWithFormat:@"App 包已组装：%@（Bundle ID %@，版本 %@（%@））", bundle.lastPathComponent, metadata[@"bundleID"], metadata[@"version"], metadata[@"build"]]);
    if (appPath) *appPath = bundle;
    return YES;
}

BOOL TMCWriteIPA(NSString *appBundlePath, NSString *ipaPath, NSError **error) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *appName = appBundlePath.lastPathComponent;
    BOOL directory = NO;
    if (![manager fileExistsAtPath:appBundlePath isDirectory:&directory] || !directory || ![appName hasSuffix:@".app"]) {
        if (error) *error = IPAFailure(20, @"App 包不存在或不是 .app 目录");
        return NO;
    }
    if ([manager fileExistsAtPath:ipaPath]) {
        if (error) *error = IPAFailure(21, @"IPA 目标已存在");
        return NO;
    }
    NSString *executable = @"";
    NSData *plistData = [NSData dataWithContentsOfFile:[appBundlePath stringByAppendingPathComponent:@"Info.plist"]];
    id plist = plistData ? [NSPropertyListSerialization propertyListWithData:plistData options:NSPropertyListImmutable format:nil error:nil] : nil;
    if ([plist isKindOfClass:NSDictionary.class] && [plist[@"CFBundleExecutable"] isKindOfClass:NSString.class]) executable = plist[@"CFBundleExecutable"];
    NSString *payload = [@"Payload" stringByAppendingPathComponent:appName];

    struct archive *writer = archive_write_new();
    struct archive_entry *entry = archive_entry_new();
    BOOL ok = writer && entry;
    if (ok) ok = archive_write_set_format_zip(writer) == ARCHIVE_OK &&
        archive_write_set_options(writer, "zip:compression=deflate") >= ARCHIVE_WARN &&
        archive_write_open_filename(writer, ipaPath.fileSystemRepresentation) == ARCHIVE_OK;
    BOOL closed = NO;
    NSDirectoryEnumerator *enumerator = ok ? [manager enumeratorAtPath:appBundlePath] : nil;
    for (NSString *relative in enumerator) {
        @autoreleasepool {
            if (!ok) break;
            NSString *full = [appBundlePath stringByAppendingPathComponent:relative];
            NSString *type = [manager attributesOfItemAtPath:full error:nil][NSFileType];
            if ([type isEqual:NSFileTypeSymbolicLink]) { [enumerator skipDescendants]; continue; }
            if (![type isEqual:NSFileTypeRegular]) continue;
            NSData *data = [NSData dataWithContentsOfFile:full options:0 error:nil];
            if (!data) { ok = NO; break; }
            NSString *pathname = [payload stringByAppendingPathComponent:relative];
            archive_entry_clear(entry);
            archive_entry_set_pathname(entry, pathname.UTF8String);
            archive_entry_set_filetype(entry, AE_IFREG);
            archive_entry_set_perm(entry, [relative isEqual:executable] ? 0755 : 0644);
            archive_entry_set_size(entry, (la_int64_t)data.length);
            if (archive_write_header(writer, entry) != ARCHIVE_OK) { ok = NO; break; }
            const char *bytes = data.bytes;
            NSUInteger offset = 0;
            while (offset < data.length) {
                NSUInteger count = MIN((NSUInteger)65536, data.length - offset);
                la_ssize_t written = archive_write_data(writer, bytes + offset, count);
                if (written <= 0 || (NSUInteger)written > count) { ok = NO; break; }
                offset += (NSUInteger)written;
            }
            if (!ok) break;
            if (archive_write_finish_entry(writer) != ARCHIVE_OK) { ok = NO; break; }
        }
    }
    if (writer && !closed) {
        if (archive_write_close(writer) != ARCHIVE_OK) ok = NO;
        closed = YES;
    }
    if (entry) archive_entry_free(entry);
    if (writer) archive_write_free(writer);
    if (!ok) {
        [manager removeItemAtPath:ipaPath error:nil];
        if (error) *error = IPAFailure(22, @"IPA 打包失败，未生成安装包");
    }
    return ok;
}
