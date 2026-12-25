#!/usr/bin/env python3
"""从源码树生成 EnergyLedger.xcodeproj / workspace / shared scheme。

采用显式 PBXFileReference（而非 Xcode 16 的 Synchronized Root Group），
以兼容 Xcode 15 / 16 / 26；重复运行会确定性重建工程文件。
"""
import hashlib
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = "EnergyLedger"
TEST = "EnergyLedgerTests"
UITEST = "EnergyLedgerUITests"
PROJ_DIR = os.path.join(ROOT, f"{APP}.xcodeproj")


def uid(key):
    return hashlib.sha1(key.encode("utf-8")).hexdigest()[:24].upper()


def collect(base, ext=None):
    found = []
    for dirpath, _, filenames in os.walk(base):
        for name in sorted(filenames):
            if ext and not name.endswith(ext):
                continue
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, ROOT).replace(os.sep, "/")
            found.append(rel)
    return sorted(found)


def q(value):
    return '"' + value + '"'


def main():
    app_sources = collect(os.path.join(ROOT, APP), ".swift")
    test_sources = collect(os.path.join(ROOT, "Tests", TEST), ".swift")
    ui_test_sources = collect(os.path.join(ROOT, "Tests", UITEST), ".swift")
    app_resources = [
        f"{APP}/Resources/Assets.xcassets",
        f"{APP}/Resources/Localizable.xcstrings",
        f"{APP}/Resources/PrivacyInfo.xcprivacy",
    ]
    test_resources = ["Tests/Fixtures"]

    lines = []
    add = lines.append

    add("// !$*UTF8*$!")
    add("{")
    add("\tarchiveVersion = 1;")
    add("\tclasses = {};")
    add("\tobjectVersion = 56;")
    add("\tobjects = {")

    # --- PBXBuildFile ---
    add("\n/* Begin PBXBuildFile section */")
    build_files = {}
    for rel in app_sources + test_sources + ui_test_sources + app_resources + test_resources:
        key = f"BF:{rel}"
        bid = uid(key)
        build_files[rel] = bid
        if rel.endswith(".swift"):
            add(f"\t\t{bid} /* {os.path.basename(rel)} in Sources */ = {{isa = PBXBuildFile; fileRef = {uid('FR:' + rel)}; }};")
        else:
            add(f"\t\t{bid} /* {os.path.basename(rel)} in Resources */ = {{isa = PBXBuildFile; fileRef = {uid('FR:' + rel)}; }};")
    add("/* End PBXBuildFile section */")

    # --- PBXContainerItemProxy ---
    proxy_ids = {"tests": uid("PROXY:tests->app"), "uitests": uid("PROXY:uitests->app")}
    add("\n/* Begin PBXContainerItemProxy section */")
    for key, pid in proxy_ids.items():
        add(f"\t\t{pid} /* PBXContainerItemProxy */ = {{")
        add("\t\t\tisa = PBXContainerItemProxy;")
        add(f"\t\t\tcontainerPortal = {uid('PROJECT')} /* Project object */;")
        add("\t\t\tproxyType = 1;")
        add(f"\t\t\tremoteGlobalIDString = {uid('TARGET:' + APP)};")
        add("\t\t\tremoteInfo = EnergyLedger;")
        add("\t\t};")
    add("/* End PBXContainerItemProxy section */")

    # --- PBXFileReference ---
    add("\n/* Begin PBXFileReference section */")
    all_refs = app_sources + test_sources + ui_test_sources + app_resources + test_resources + [
        f"{APP}/Info.plist",
        f"{APP}/EnergyLedger.entitlements",
        "Products/EnergyLedger.app",
        "Products/EnergyLedgerTests.xctest",
        "Products/EnergyLedgerUITests.xctest",
    ]
    for rel in all_refs:
        fid = uid("FR:" + rel)
        name = os.path.basename(rel)
        if rel.startswith("Products/"):
            ftype = "wrapper.application" if rel.endswith(".app") else "wrapper.cfbundle"
            add(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; explicitFileType = {ftype}; includeInIndex = 0; path = {q(name)}; sourceTree = BUILT_PRODUCTS_DIR; }};")
        elif rel.endswith(".swift"):
            add(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {q(name)}; sourceTree = \"<group>\"; }};")
        elif rel.endswith(".xcassets"):
            add(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = {q(name)}; sourceTree = \"<group>\"; }};")
        elif rel.endswith(".xcstrings"):
            add(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = file.xcstrings; path = {q(name)}; sourceTree = \"<group>\"; }};")
        elif rel.endswith(".xcprivacy"):
            add(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = {q(name)}; sourceTree = \"<group>\"; }};")
        elif rel.endswith(".plist") or rel.endswith(".entitlements"):
            add(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = {q(name)}; sourceTree = \"<group>\"; }};")
        elif rel == "Tests/Fixtures":
            add(f"\t\t{fid} /* Fixtures */ = {{isa = PBXFileReference; lastKnownFileType = folder; path = Fixtures; sourceTree = \"<group>\"; }};")
    add("/* End PBXFileReference section */")

    # --- PBXFrameworksBuildPhase ---
    add("\n/* Begin PBXFrameworksBuildPhase section */")
    for target in (APP, TEST, UITEST):
        add(f"\t\t{uid('FW:' + target)} /* Frameworks */ = {{")
        add("\t\t\tisa = PBXFrameworksBuildPhase;")
        add("\t\t\tbuildActionMask = 2147483647;")
        add("\t\t\tfiles = (")
        add("\t\t\t);")
        add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        add("\t\t};")
    add("/* End PBXFrameworksBuildPhase section */")

    # --- PBXGroup hierarchy ---
    all_dirs = set()
    for rel in all_refs:
        parts = rel.split("/")[:-1]
        for i in range(1, len(parts) + 1):
            all_dirs.add("/".join(parts[:i]))
    all_dirs.add("Products")

    def children_of(group_path):
        items = []
        subdirs = set()
        for d in all_dirs:
            if d == group_path:
                continue
            parent = d.rsplit("/", 1)[0] if "/" in d else ""
            if parent == group_path:
                subdirs.add(d.split("/")[-1])
        for sub in sorted(subdirs):
            child_path = f"{group_path}/{sub}" if group_path else sub
            items.append((uid("GRP:" + child_path), sub, "group"))
        for rel in all_refs:
            parent = rel.rsplit("/", 1)[0] if "/" in rel else ""
            if parent == group_path:
                items.append((uid("FR:" + rel), os.path.basename(rel), "file"))
        return sorted(items, key=lambda x: (0 if x[2] == "group" else 1, x[1]))

    add("\n/* Begin PBXGroup section */")
    add(f"\t\t{uid('GROUP:ROOT')} = {{")
    add("\t\t\tisa = PBXGroup;")
    add("\t\t\tchildren = (")
    for item in children_of(""):
        add(f"\t\t\t\t{item[0]} /* {item[1]} */,")
    add("\t\t\t);")
    add("\t\t\tsourceTree = \"<group>\";")
    add("\t\t};")
    for d in sorted(all_dirs):
        add(f"\t\t{uid('GRP:' + d)} /* {d.split('/')[-1]} */ = {{")
        add("\t\t\tisa = PBXGroup;")
        add("\t\t\tchildren = (")
        for item in children_of(d):
            add(f"\t\t\t\t{item[0]} /* {item[1]} */,")
        add("\t\t\t);")
        add(f"\t\t\tpath = {q(d.split('/')[-1])};")
        add("\t\t\tsourceTree = \"<group>\";")
        add("\t\t};")
    add("/* End PBXGroup section */")

    # --- PBXNativeTarget ---
    add("\n/* Begin PBXNativeTarget section */")
    for target in (APP, TEST, UITEST):
        tid = uid("TARGET:" + target)
        is_app = target == APP
        dep_key = "tests->app" if target == TEST else "uitests->app"
        deps = [uid("DEP:" + dep_key)] if not is_app else []
        phases = [
            uid("SRC:" + target),
            uid("FW:" + target),
            uid("RES:" + target),
        ]
        add(f"\t\t{tid} /* {target} */ = {{")
        add("\t\t\tisa = PBXNativeTarget;")
        add("\t\t\tbuildConfigurationList = " + uid("CFG:" + target) + f" /* Build configuration list for PBXNativeTarget {q(target)} */;")
        add("\t\t\tbuildPhases = (")
        for p in phases:
            add(f"\t\t\t\t{p},")
        add("\t\t\t);")
        add("\t\t\tbuildRules = (")
        add("\t\t\t);")
        add("\t\t\tdependencies = (")
        for d in deps:
            add(f"\t\t\t\t{d},")
        add("\t\t\t);")
        name = f"{target}.app" if is_app else f"{target}.xctest"
        add(f"\t\t\tname = {q(target)};")
        add(f"\t\t\tproductName = {q(target)};")
        add(f"\t\t\tproductReference = {uid('FR:Products/' + name)} /* {name} */;")
        ptype = "application" if is_app else ("bundle.unit-test" if target == TEST else "bundle.ui-testing")
        add(f"\t\t\tproductType = \"com.apple.product-type.{ptype}\";")
        add("\t\t};")
    add("/* End PBXNativeTarget section */")

    # --- PBXProject ---
    add("\n/* Begin PBXProject section */")
    add(f"\t\t{uid('PROJECT')} /* Project object */ = {{")
    add("\t\t\tisa = PBXProject;")
    add("\t\t\tattributes = {")
    add("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
    add("\t\t\t\tLastSwiftUpdateCheck = 1600;")
    add("\t\t\t\tLastUpgradeCheck = 1600;")
    add("\t\t\t\tTargetAttributes = {")
    add(f"\t\t\t\t\t{uid('TARGET:' + APP)} = {{CreatedOnToolsVersion = 15.0; }};")
    add(f"\t\t\t\t\t{uid('TARGET:' + TEST)} = {{CreatedOnToolsVersion = 15.0; TestTargetID = {uid('TARGET:' + APP)}; }};")
    add(f"\t\t\t\t\t{uid('TARGET:' + UITEST)} = {{CreatedOnToolsVersion = 15.0; TestTargetID = {uid('TARGET:' + APP)}; }};")
    add("\t\t\t\t};")
    add("\t\t\t};")
    add("\t\t\tbuildConfigurationList = " + uid("CFG:PROJECT") + " /* Build configuration list for PBXProject \"EnergyLedger\" */;")
    add("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
    add("\t\t\tdevelopmentRegion = zh_CN;")
    add("\t\t\thasScannedForEncodings = 0;")
    add("\t\t\tknownRegions = (zh_Hans, en, Base);")
    add(f"\t\t\tmainGroup = {uid('GROUP:ROOT')};")
    add("\t\t\tproductRefGroup = " + uid("GRP:Products") + " /* Products */;")
    add("\t\t\tprojectDirPath = \"\";")
    add("\t\t\tprojectRoot = \"\";")
    add("\t\t\ttargets = (")
    add(f"\t\t\t\t{uid('TARGET:' + APP)} /* EnergyLedger */,")
    add(f"\t\t\t\t{uid('TARGET:' + TEST)} /* EnergyLedgerTests */,")
    add(f"\t\t\t\t{uid('TARGET:' + UITEST)} /* EnergyLedgerUITests */,")
    add("\t\t\t);")
    add("\t\t};")
    add("/* End PBXProject section */")

    # --- PBXSourcesBuildPhase ---
    add("\n/* Begin PBXSourcesBuildPhase section */")
    for target, sources in ((APP, app_sources), (TEST, test_sources), (UITEST, ui_test_sources)):
        add(f"\t\t{uid('SRC:' + target)} /* Sources */ = {{")
        add("\t\t\tisa = PBXSourcesBuildPhase;")
        add("\t\t\tbuildActionMask = 2147483647;")
        add("\t\t\tfiles = (")
        for rel in sources:
            add(f"\t\t\t\t{build_files[rel]} /* {os.path.basename(rel)} in Sources */,")
        add("\t\t\t);")
        add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        add("\t\t};")
    add("/* End PBXSourcesBuildPhase section */")

    # --- PBXResourcesBuildPhase ---
    add("\n/* Begin PBXResourcesBuildPhase section */")
    for target, resources in ((APP, app_resources), (TEST, test_resources)):
        add(f"\t\t{uid('RES:' + target)} /* Resources */ = {{")
        add("\t\t\tisa = PBXResourcesBuildPhase;")
        add("\t\t\tbuildActionMask = 2147483647;")
        add("\t\t\tfiles = (")
        for rel in resources:
            add(f"\t\t\t\t{build_files[rel]} /* {os.path.basename(rel)} in Resources */,")
        add("\t\t\t);")
        add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        add("\t\t};")
    add("/* End PBXResourcesBuildPhase section */")

    # --- PBXTargetDependency ---
    add("\n/* Begin PBXTargetDependency section */")
    for dep_key in ("tests->app", "uitests->app"):
        add(f"\t\t{uid('DEP:' + dep_key)} /* PBXTargetDependency */ = {{")
        add("\t\t\tisa = PBXTargetDependency;")
        add(f"\t\t\ttarget = {uid('TARGET:' + APP)} /* EnergyLedger */;")
        add(f"\t\t\ttargetProxy = {proxy_ids[dep_key.split('->')[0]]} /* PBXContainerItemProxy */;")
        add("\t\t};")
    add("/* End PBXTargetDependency section */")

    # --- XCBuildConfiguration ---
    add("\n/* Begin XCBuildConfiguration section */")
    project_common = [
        "ALWAYS_SEARCH_USER_PATHS = NO;",
        "CLANG_ENABLE_MODULES = YES;",
        "CLANG_ENABLE_OBJC_ARC = YES;",
        "CLANG_WARN_DOCUMENTATION_COMMENTS = YES;",
        "ENABLE_STRICT_OBJC_MSGSEND = YES;",
        "GCC_NO_COMMON_BLOCKS = YES;",
        "IPHONEOS_DEPLOYMENT_TARGET = 17.0;",
        "SDKROOT = iphoneos;",
        "SWIFT_OPTIMIZATION_LEVEL = \"-Onone\";",
        "SWIFT_VERSION = 5.0;",
    ]
    for config in ("Debug", "Release"):
        cid = uid("CFG:PROJECT:" + config)
        add(f"\t\t{cid} /* {config} */ = {{")
        add("\t\t\tisa = XCBuildConfiguration;")
        add("\t\t\tbuildSettings = {")
        for s in project_common:
            add("\t\t\t\t" + s)
        if config == "Release":
            add("\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;")
            add("\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = \"-O\";")
        else:
            add("\t\t\t\tENABLE_TESTABILITY = YES;")
        add("\t\t\t};")
        add(f"\t\t\tname = {config};")
        add("\t\t};")

    app_common = [
        "ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;",
        "CODE_SIGN_ENTITLEMENTS = EnergyLedger/EnergyLedger.entitlements;",
        "CODE_SIGN_STYLE = Automatic;",
        "CURRENT_PROJECT_VERSION = 1;",
        "DEVELOPMENT_TEAM = \"\";",
        "GENERATE_INFOPLIST_FILE = NO;",
        "INFOPLIST_FILE = EnergyLedger/Info.plist;",
        "IPHONEOS_DEPLOYMENT_TARGET = 17.0;",
        "MARKETING_VERSION = 1.0.0;",
        "PRODUCT_BUNDLE_IDENTIFIER = com.energyledger.app;",
        "PRODUCT_NAME = \"$(TARGET_NAME)\";",
        "SWIFT_EMIT_LOC_STRINGS = YES;",
        "SWIFT_VERSION = 5.0;",
        "TARGETED_DEVICE_FAMILY = 1;",
        "ENABLE_USER_SCRIPT_SANDBOXING = YES;",
    ]
    ui_test_common = [
        "CODE_SIGN_STYLE = Automatic;",
        "CURRENT_PROJECT_VERSION = 1;",
        "DEVELOPMENT_TEAM = \"\";",
        "GENERATE_INFOPLIST_FILE = YES;",
        "IPHONEOS_DEPLOYMENT_TARGET = 17.0;",
        "MARKETING_VERSION = 1.0.0;",
        "PRODUCT_BUNDLE_IDENTIFIER = com.energyledger.appUITests;",
        "PRODUCT_NAME = \"$(TARGET_NAME)\";",
        "SWIFT_VERSION = 5.0;",
        "TARGETED_DEVICE_FAMILY = 1;",
        "TEST_TARGET_NAME = EnergyLedger;",
    ]
    test_common = [
        "BUNDLE_LOADER = \"$(TEST_HOST)\";",
        "CODE_SIGN_STYLE = Automatic;",
        "CURRENT_PROJECT_VERSION = 1;",
        "DEVELOPMENT_TEAM = \"\";",
        "GENERATE_INFOPLIST_FILE = YES;",
        "IPHONEOS_DEPLOYMENT_TARGET = 17.0;",
        "MARKETING_VERSION = 1.0.0;",
        "PRODUCT_BUNDLE_IDENTIFIER = com.energyledger.appTests;",
        "PRODUCT_NAME = \"$(TARGET_NAME)\";",
        "SWIFT_VERSION = 5.0;",
        "TARGETED_DEVICE_FAMILY = 1;",
        "TEST_HOST = \"$(BUILT_PRODUCTS_DIR)/EnergyLedger.app/EnergyLedger\";",
    ]
    for config in ("Debug", "Release"):
        for target, common in ((APP, app_common), (TEST, test_common), (UITEST, ui_test_common)):
            cid = uid(f"CFG:{target}:{config}")
            add(f"\t\t{cid} /* {config} */ = {{")
            add("\t\t\tisa = XCBuildConfiguration;")
            add("\t\t\tbuildSettings = {")
            for s in common:
                add("\t\t\t\t" + s)
            if config == "Debug":
                add("\t\t\t\tENABLE_TESTABILITY = YES;")
            add("\t\t\t};")
            add(f"\t\t\tname = {config};")
            add("\t\t};")
    add("/* End XCBuildConfiguration section */")

    # --- XCConfigurationList ---
    add("\n/* Begin XCConfigurationList section */")
    for key, label in [("PROJECT", "PBXProject \"EnergyLedger\""), ("EnergyLedger", "PBXNativeTarget \"EnergyLedger\""), ("EnergyLedgerTests", "PBXNativeTarget \"EnergyLedgerTests\""), ("EnergyLedgerUITests", "PBXNativeTarget \"EnergyLedgerUITests\"")]:
        add(f"\t\t{uid('CFG:' + key)} /* Build configuration list for {label} */ = {{")
        add("\t\t\tisa = XCConfigurationList;")
        add("\t\t\tbuildConfigurations = (")
        add(f"\t\t\t\t{uid('CFG:' + key + ':Debug')} /* Debug */,")
        add(f"\t\t\t\t{uid('CFG:' + key + ':Release')} /* Release */,")
        add("\t\t\t);")
        add("\t\t\tdefaultConfigurationIsVisible = 0;")
        add("\t\t\tdefaultConfigurationName = Release;")
        add("\t\t};")
    add("/* End XCConfigurationList section */")

    add("\t};")
    add(f"\trootObject = {uid('PROJECT')} /* Project object */;")
    add("}")

    os.makedirs(PROJ_DIR, exist_ok=True)
    with open(os.path.join(PROJ_DIR, "project.pbxproj"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")

    workspace = os.path.join(PROJ_DIR, "project.xcworkspace")
    os.makedirs(workspace, exist_ok=True)
    with open(os.path.join(workspace, "contents.xcworkspacedata"), "w", encoding="utf-8") as f:
        f.write('<?xml version="1.0" encoding="UTF-8"?>\n'
                '<Workspace version="1.0">\n'
                '   <FileRef location="self:EnergyLedger.xcodeproj">\n'
                '   </FileRef>\n'
                '</Workspace>\n')

    scheme_dir = os.path.join(PROJ_DIR, "xcshareddata", "xcschemes")
    os.makedirs(scheme_dir, exist_ok=True)
    with open(os.path.join(scheme_dir, "EnergyLedger.xcscheme"), "w", encoding="utf-8") as f:
        f.write(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid('TARGET:' + APP)}" BuildableName="EnergyLedger.app" BlueprintName="EnergyLedger" ReferencedContainer="container:EnergyLedger.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
      <Testables>
         <TestableReference skipped="NO">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid('TARGET:' + TEST)}" BuildableName="EnergyLedgerTests.xctest" BlueprintName="EnergyLedgerTests" ReferencedContainer="container:EnergyLedger.xcodeproj"/>
         </TestableReference>
         <TestableReference skipped="NO">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid('TARGET:' + UITEST)}" BuildableName="EnergyLedgerUITests.xctest" BlueprintName="EnergyLedgerUITests" ReferencedContainer="container:EnergyLedger.xcodeproj"/>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid('TARGET:' + APP)}" BuildableName="EnergyLedger.app" BlueprintName="EnergyLedger" ReferencedContainer="container:EnergyLedger.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid('TARGET:' + APP)}" BuildableName="EnergyLedger.app" BlueprintName="EnergyLedger" ReferencedContainer="container:EnergyLedger.xcodeproj"/>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration="Debug"/>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''')
    print(f"Xcode project generated: {len(app_sources)} app sources, {len(test_sources)} unit-test sources, {len(ui_test_sources)} ui-test sources, {len(app_resources)} app resources")


if __name__ == "__main__":
    main()
