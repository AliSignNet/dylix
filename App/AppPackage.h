// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>
#include <stdio.h>

// Standalone products linked by the bundled LLD: a bare arm64 MH_EXECUTE image,
// or a minimal .app bundle that can be archived into an unsigned IPA.
// Package managers are not involved here; the resulting IPA carries no signature.

FOUNDATION_EXPORT NSString *TMCOutputKindForConfig(NSDictionary *config);

// Resolves byte-safe bundle metadata. Invalid explicit values are rejected at
// project validation time; this also falls back so a build never emits an
// unusable Info.plist.
FOUNDATION_EXPORT NSDictionary *TMCAppBundleMetadata(NSDictionary *config, NSString *product, NSString *minimumOS);

// Builds <build>/<executable>.app from the staged executable and appResources.
// appPath (optional) receives the created bundle path.
FOUNDATION_EXPORT BOOL TMCAssembleAppBundle(NSString *build, NSString *stagedExecutable, NSDictionary *metadata,
                                            NSDictionary *config, NSString *projectRoot, NSString **appPath,
                                            FILE *log, NSError **error);

// Writes an unsigned Payload/<name>.app tree using the already linked libarchive.
FOUNDATION_EXPORT BOOL TMCWriteIPA(NSString *appBundlePath, NSString *ipaPath, NSError **error);
