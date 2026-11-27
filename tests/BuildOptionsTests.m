#import <Foundation/Foundation.h>
#import "../App/OutputNaming.h"
int main(void){@autoreleasepool{
 NSUserDefaults *u=[[NSUserDefaults alloc] initWithSuiteName:@"local.tmc.options.tests"];[u removePersistentDomainForName:@"local.tmc.options.tests"];
 NSDictionary *d=TMCEffectiveBuildOptions(@{},u);NSCAssert([d[@"package"] boolValue]&&[d[@"packageSchemes"] isEqual:@[@"rootless"]],@"factory defaults");
 NSCAssert([d[@"cxxStandard"] isEqual:@"gnu++17"],@"GNU C++17 default");
 NSCAssert([TMCEffectiveBuildOptions(@{@"cxxStandard":@"c++17"},u)[@"cxxStandard"] isEqual:@"c++17"],@"project C++ standard override");
 [u setBool:NO forKey:@"StudioPackageEnabled"];[u setObject:@[@"rootless",@"rootful",@"roothide"] forKey:@"StudioPackageSchemes"];[u setObject:@"Global-{name}" forKey:@"StudioOutputPattern-deb"];
 d=TMCEffectiveBuildOptions(@{},u);NSCAssert(![d[@"package"] boolValue]&&[d[@"packageSchemes"] count]==3&&[d[@"outputPattern-deb"] isEqual:@"Global-{name}"],@"inherit all global defaults");
 d=TMCEffectiveBuildOptions(@{@"package":@YES,@"packageSchemes":@[@"roothide"],@"outputPattern-deb":@"Local-{version}"},u);NSCAssert([d[@"package"] boolValue]&&[d[@"packageSchemes"] isEqual:@[@"roothide"]]&&[d[@"outputPattern-deb"] isEqual:@"Local-{version}"],@"project overrides independent");
 d=TMCEffectiveBuildOptions(@{@"outputPattern-deb":@"",@"packageScheme":@"rootful"},u);NSCAssert([d[@"packageSchemes"] isEqual:@[@"rootful"]]&&[d[@"outputPattern-deb"] isEqual:@"Global-{name}"],@"legacy scheme and empty names");
 [u setObject:@"New-{name}" forKey:@"StudioOutputPattern-deb"];d=TMCEffectiveBuildOptions(@{},u);NSCAssert([d[@"outputPattern-deb"] isEqual:@"New-{name}"],@"inherit follows future changes");
 [u setBool:NO forKey:@"StudioExportDylib"];d=TMCEffectiveBuildOptions(@{},u);NSCAssert(![d[@"exportDylib"] boolValue],@"inherit dylib default");d=TMCEffectiveBuildOptions(@{@"exportDylib":@YES},u);NSCAssert([d[@"exportDylib"] boolValue],@"override dylib independent from deb");
 d=TMCEffectiveBuildOptions(@{},u);NSCAssert([d[@"outputKind"] isEqual:@"dylib"]&&[d[@"outputPattern-ipa"] isEqual:@"{name}_{version}"]&&[d[@"outputPattern-binary"] isEqual:@"{name}"],@"standalone factory defaults");
 [u setObject:@"app" forKey:@"StudioOutputKind"];d=TMCEffectiveBuildOptions(@{@"outputKind":@"executable"},u);NSCAssert([d[@"outputKind"] isEqual:@"executable"],@"project output kind overrides global");
 [u removePersistentDomainForName:@"local.tmc.options.tests"];puts("BuildOptions: 9 scenarios passed");
}return 0;}
