#!/usr/bin/env python3
"""Generate a clean, self-contained Xcode project (NotizenSync.xcodeproj)
for macOS (NotizenSyncMac) and iOS / iPhone SE 2022 (NotizenSynciOS)
sharing NotizenCore and SwiftUI Sources.
"""

import hashlib
import os
from pathlib import Path

APPLE_DIR = Path(__file__).resolve().parent.parent
OUT_DIR = APPLE_DIR / "NotizenSync.xcodeproj"


def oid(seed: str) -> str:
    return hashlib.md5(seed.encode("utf-8")).hexdigest()[:24].upper()


def collect_swift_files(rel_dir: str):
    d = APPLE_DIR / rel_dir
    return sorted(f"{rel_dir}/{p.name}" for p in d.glob("*.swift"))


def main():
    core_files = collect_swift_files("Sources/NotizenCore")
    app_files = collect_swift_files("Sources/NotizenSyncApp")

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    schemes_dir = OUT_DIR / "xcshareddata" / "xcschemes"
    schemes_dir.mkdir(parents=True, exist_ok=True)

    pbx_file_refs = []
    pbx_build_files = []

    core_build_ids = []
    mac_build_ids = []
    ios_build_ids = []
    core_group_children = []
    app_group_children = []

    for rel in core_files:
        name = Path(rel).name
        fref = oid(f"fref:{rel}")
        bref = oid(f"bref:core:{rel}")
        core_group_children.append((fref, name))
        core_build_ids.append((bref, fref, name))
        pbx_file_refs.append(
            f'\t\t{fref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel}"; sourceTree = "<group>"; }};'
        )
        pbx_build_files.append(
            f'\t\t{bref} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fref} /* {name} */; }};'
        )

    for rel in app_files:
        name = Path(rel).name
        fref = oid(f"fref:{rel}")
        b_mac = oid(f"bref:mac:{rel}")
        b_ios = oid(f"bref:ios:{rel}")
        app_group_children.append((fref, name))
        mac_build_ids.append((b_mac, fref, name))
        ios_build_ids.append((b_ios, fref, name))
        pbx_file_refs.append(
            f'\t\t{fref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel}"; sourceTree = "<group>"; }};'
        )
        pbx_build_files.append(
            f'\t\t{b_mac} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fref} /* {name} */; }};'
        )
        pbx_build_files.append(
            f'\t\t{b_ios} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fref} /* {name} */; }};'
        )

    # Resources & Plists
    assets_ref = oid("fref:Assets.xcassets")
    info_mac_ref = oid("fref:Info-macOS.plist")
    info_ios_ref = oid("fref:Info-iOS.plist")
    sqlite_ref = oid("fref:libsqlite3.tbd")

    assets_mac_build = oid("bref:mac:Assets.xcassets")
    assets_ios_build = oid("bref:ios:Assets.xcassets")
    sqlite_core_build = oid("bref:core:libsqlite3.tbd")
    sqlite_mac_build = oid("bref:mac:libsqlite3.tbd")
    sqlite_ios_build = oid("bref:ios:libsqlite3.tbd")

    # Products
    core_prod_ref = oid("prod:NotizenCore.framework")
    mac_prod_ref = oid("prod:NotizenSyncMac.app")
    ios_prod_ref = oid("prod:NotizenSynciOS.app")
    core_mac_link = oid("bref:mac:NotizenCore.framework")
    core_ios_link = oid("bref:ios:NotizenCore.framework")

    pbx_file_refs.extend([
        f'\t\t{assets_ref} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = "Assets.xcassets"; path = "Resources/Assets.xcassets"; sourceTree = "<group>"; }};',
        f'\t\t{info_mac_ref} /* Info-macOS.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = "Info-macOS.plist"; path = "Configs/Info-macOS.plist"; sourceTree = "<group>"; }};',
        f'\t\t{info_ios_ref} /* Info-iOS.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = "Info-iOS.plist"; path = "Configs/Info-iOS.plist"; sourceTree = "<group>"; }};',
        f'\t\t{sqlite_ref} /* libsqlite3.tbd */ = {{isa = PBXFileReference; lastKnownFileType = "sourcecode.text-based-dylib-definition"; name = "libsqlite3.tbd"; path = "usr/lib/libsqlite3.tbd"; sourceTree = SDKROOT; }};',
        f'\t\t{core_prod_ref} /* NotizenCore.framework */ = {{isa = PBXFileReference; explicitFileType = wrapper.framework; includeInIndex = 0; path = "NotizenCore.framework"; sourceTree = BUILT_PRODUCTS_DIR; }};',
        f'\t\t{mac_prod_ref} /* NotizenSync.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "NotizenSync.app"; sourceTree = BUILT_PRODUCTS_DIR; }};',
        f'\t\t{ios_prod_ref} /* NotizenSynciOS.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "NotizenSynciOS.app"; sourceTree = BUILT_PRODUCTS_DIR; }};',
    ])

    pbx_build_files.extend([
        f'\t\t{assets_mac_build} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {assets_ref} /* Assets.xcassets */; }};',
        f'\t\t{assets_ios_build} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {assets_ref} /* Assets.xcassets */; }};',
        f'\t\t{sqlite_core_build} /* libsqlite3.tbd in Frameworks */ = {{isa = PBXBuildFile; fileRef = {sqlite_ref} /* libsqlite3.tbd */; }};',
        f'\t\t{sqlite_mac_build} /* libsqlite3.tbd in Frameworks */ = {{isa = PBXBuildFile; fileRef = {sqlite_ref} /* libsqlite3.tbd */; }};',
        f'\t\t{sqlite_ios_build} /* libsqlite3.tbd in Frameworks */ = {{isa = PBXBuildFile; fileRef = {sqlite_ref} /* libsqlite3.tbd */; }};',
        f'\t\t{core_mac_link} /* NotizenCore.framework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {core_prod_ref} /* NotizenCore.framework */; }};',
        f'\t\t{core_ios_link} /* NotizenCore.framework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {core_prod_ref} /* NotizenCore.framework */; }};',
    ])

    # Targets & Phases
    core_target = oid("target:NotizenCore")
    mac_target = oid("target:NotizenSyncMac")
    ios_target = oid("target:NotizenSynciOS")
    project_id = oid("project:NotizenSync")

    core_sources_phase = oid("phase:sources:core")
    mac_sources_phase = oid("phase:sources:mac")
    ios_sources_phase = oid("phase:sources:ios")
    core_fw_phase = oid("phase:fw:core")
    mac_fw_phase = oid("phase:fw:mac")
    ios_fw_phase = oid("phase:fw:ios")
    mac_res_phase = oid("phase:res:mac")
    ios_res_phase = oid("phase:res:ios")

    dep_mac_core = oid("dep:mac:core")
    dep_ios_core = oid("dep:ios:core")
    proxy_mac_core = oid("proxy:mac:core")
    proxy_ios_core = oid("proxy:ios:core")

    root_group = oid("group:root")
    core_group = oid("group:core")
    app_group = oid("group:app")
    res_group = oid("group:resources")
    cfg_group = oid("group:configs")
    fw_group = oid("group:frameworks")
    prod_group = oid("group:products")

    proj_cfg_list = oid("cfglist:project")
    core_cfg_list = oid("cfglist:core")
    mac_cfg_list = oid("cfglist:mac")
    ios_cfg_list = oid("cfglist:ios")

    proj_dbg, proj_rel = oid("cfg:proj:dbg"), oid("cfg:proj:rel")
    core_dbg, core_rel = oid("cfg:core:dbg"), oid("cfg:core:rel")
    mac_dbg, mac_rel = oid("cfg:mac:dbg"), oid("cfg:mac:rel")
    ios_dbg, ios_rel = oid("cfg:ios:dbg"), oid("cfg:ios:rel")

    def group_list(entries):
        return "\n".join(f'\t\t\t\t{fid} /* {name} */,' for fid, name in entries)

    def build_list(entries):
        return "\n".join(f'\t\t\t\t{bid} /* {name} */,' for bid, _, name in entries)

    pbxproj = f'''// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
{chr(10).join(pbx_build_files)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
\t\t{proxy_mac_core} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {project_id} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {core_target};
\t\t\tremoteInfo = NotizenCore;
\t\t}};
\t\t{proxy_ios_core} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {project_id} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {core_target};
\t\t\tremoteInfo = NotizenCore;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXFileReference section */
{chr(10).join(pbx_file_refs)}
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{core_fw_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{sqlite_core_build} /* libsqlite3.tbd in Frameworks */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{mac_fw_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{core_mac_link} /* NotizenCore.framework in Frameworks */,
\t\t\t\t{sqlite_mac_build} /* libsqlite3.tbd in Frameworks */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ios_fw_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{core_ios_link} /* NotizenCore.framework in Frameworks */,
\t\t\t\t{sqlite_ios_build} /* libsqlite3.tbd in Frameworks */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{root_group} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{core_group} /* NotizenCore */,
\t\t\t\t{app_group} /* NotizenSyncApp */,
\t\t\t\t{res_group} /* Resources */,
\t\t\t\t{cfg_group} /* Configs */,
\t\t\t\t{fw_group} /* Frameworks */,
\t\t\t\t{prod_group} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{core_group} /* NotizenCore */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{group_list(core_group_children)}
\t\t\t);
\t\t\tname = NotizenCore;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{app_group} /* NotizenSyncApp */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{group_list(app_group_children)}
\t\t\t);
\t\t\tname = NotizenSyncApp;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{res_group} /* Resources */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{assets_ref} /* Assets.xcassets */,
\t\t\t);
\t\t\tname = Resources;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{cfg_group} /* Configs */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{info_mac_ref} /* Info-macOS.plist */,
\t\t\t\t{info_ios_ref} /* Info-iOS.plist */,
\t\t\t);
\t\t\tname = Configs;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{fw_group} /* Frameworks */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{sqlite_ref} /* libsqlite3.tbd */,
\t\t\t);
\t\t\tname = Frameworks;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{prod_group} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{core_prod_ref} /* NotizenCore.framework */,
\t\t\t\t{mac_prod_ref} /* NotizenSync.app */,
\t\t\t\t{ios_prod_ref} /* NotizenSynciOS.app */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{core_target} /* NotizenCore */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {core_cfg_list} /* Build configuration list for PBXNativeTarget "NotizenCore" */;
\t\t\tbuildPhases = (
\t\t\t\t{core_sources_phase} /* Sources */,
\t\t\t\t{core_fw_phase} /* Frameworks */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = NotizenCore;
\t\t\tproductName = NotizenCore;
\t\t\tproductReference = {core_prod_ref} /* NotizenCore.framework */;
\t\t\tproductType = "com.apple.product-type.framework";
\t\t}};
\t\t{mac_target} /* NotizenSyncMac */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {mac_cfg_list} /* Build configuration list for PBXNativeTarget "NotizenSyncMac" */;
\t\t\tbuildPhases = (
\t\t\t\t{mac_sources_phase} /* Sources */,
\t\t\t\t{mac_fw_phase} /* Frameworks */,
\t\t\t\t{mac_res_phase} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{dep_mac_core} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = NotizenSyncMac;
\t\t\tproductName = NotizenSync;
\t\t\tproductReference = {mac_prod_ref} /* NotizenSync.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{ios_target} /* NotizenSynciOS */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ios_cfg_list} /* Build configuration list for PBXNativeTarget "NotizenSynciOS" */;
\t\t\tbuildPhases = (
\t\t\t\t{ios_sources_phase} /* Sources */,
\t\t\t\t{ios_fw_phase} /* Frameworks */,
\t\t\t\t{ios_res_phase} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{dep_ios_core} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = NotizenSynciOS;
\t\t\tproductName = NotizenSynciOS;
\t\t\tproductReference = {ios_prod_ref} /* NotizenSynciOS.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{project_id} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastUpgradeCheck = 2720;
\t\t\t}};
\t\t\tbuildConfigurationList = {proj_cfg_list} /* Build configuration list for PBXProject "NotizenSync" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = de;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\tde,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {root_group};
\t\t\tproductRefGroup = {prod_group} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{core_target} /* NotizenCore */,
\t\t\t\t{mac_target} /* NotizenSyncMac */,
\t\t\t\t{ios_target} /* NotizenSynciOS */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{mac_res_phase} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{assets_mac_build} /* Assets.xcassets in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ios_res_phase} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{assets_ios_build} /* Assets.xcassets in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{core_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{build_list(core_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{mac_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{build_list(mac_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ios_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{build_list(ios_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{dep_mac_core} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {core_target} /* NotizenCore */;
\t\t\ttargetProxy = {proxy_mac_core} /* PBXContainerItemProxy */;
\t\t}};
\t\t{dep_ios_core} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {core_target} /* NotizenCore */;
\t\t\ttargetProxy = {proxy_ios_core} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
\t\t{proj_dbg} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tENABLE_TESTABILITY = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 14.0;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{proj_rel} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 14.0;
\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{core_dbg} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tDEFINES_MODULE = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tMACH_O_TYPE = staticlib;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = de.thomas.notizensync.core;
\t\t\t\tPRODUCT_NAME = NotizenCore;
\t\t\t\tSKIP_INSTALL = YES;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx";
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{core_rel} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tDEFINES_MODULE = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tMACH_O_TYPE = staticlib;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = de.thomas.notizensync.core;
\t\t\t\tPRODUCT_NAME = NotizenCore;
\t\t\t\tSKIP_INSTALL = YES;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx";
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{mac_dbg} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCOMBINE_HIDPI_IMAGES = YES;
\t\t\t\tINFOPLIST_FILE = Configs/Info-macOS.plist;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = de.thomas.notizensync;
\t\t\t\tPRODUCT_NAME = NotizenSync;
\t\t\t\tSDKROOT = macosx;
\t\t\t\tSUPPORTED_PLATFORMS = macosx;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{mac_rel} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCOMBINE_HIDPI_IMAGES = YES;
\t\t\t\tINFOPLIST_FILE = Configs/Info-macOS.plist;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = de.thomas.notizensync;
\t\t\t\tPRODUCT_NAME = NotizenSync;
\t\t\t\tSDKROOT = macosx;
\t\t\t\tSUPPORTED_PLATFORMS = macosx;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ios_dbg} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tINFOPLIST_FILE = Configs/Info-iOS.plist;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = de.thomas.notizensync;
\t\t\t\tPRODUCT_NAME = NotizenSync;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t\tTARGETED_DEVICE_FAMILY = 1;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ios_rel} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tINFOPLIST_FILE = Configs/Info-iOS.plist;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = de.thomas.notizensync;
\t\t\t\tPRODUCT_NAME = NotizenSync;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t\tTARGETED_DEVICE_FAMILY = 1;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{proj_cfg_list} /* Build configuration list for PBXProject "NotizenSync" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{proj_dbg} /* Debug */,
\t\t\t\t{proj_rel} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{core_cfg_list} /* Build configuration list for PBXNativeTarget "NotizenCore" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{core_dbg} /* Debug */,
\t\t\t\t{core_rel} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{mac_cfg_list} /* Build configuration list for PBXNativeTarget "NotizenSyncMac" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{mac_dbg} /* Debug */,
\t\t\t\t{mac_rel} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{ios_cfg_list} /* Build configuration list for PBXNativeTarget "NotizenSynciOS" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ios_dbg} /* Debug */,
\t\t\t\t{ios_rel} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
/* End XCConfigurationList section */

\t}};
\trootObject = {project_id} /* Project object */;
}}
'''
    (OUT_DIR / "project.pbxproj").write_text(pbxproj, encoding="utf-8")

    def write_scheme(name: str, target_id: str, prod_name: str):
        xml = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "2720"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_id}"
               BuildableName = "{prod_name}"
               BlueprintName = "{name}"
               ReferencedContainer = "container:NotizenSync.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "{prod_name}"
            BlueprintName = "{name}"
            ReferencedContainer = "container:NotizenSync.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
</Scheme>
'''
        (schemes_dir / f"{name}.xcscheme").write_text(xml, encoding="utf-8")

    write_scheme("NotizenSynciOS", ios_target, "NotizenSync.app")
    write_scheme("NotizenSyncMac", mac_target, "NotizenSync.app")
    print(f"Generated {OUT_DIR}")


if __name__ == "__main__":
    main()
