#!/bin/bash
#
#  Mirage Wallpaper
#
#  Copyright © 2026 王孝慈. All rights reserved.
#

set -euo pipefail

APP="${1:?Usage: build_steam_service.sh <Mirage.app> [root] [architectures]}"
ROOT="${2:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
ARCHITECTURES="${3:-$(uname -m)}"
PROJECT="$ROOT/SteamService/MirageSteamService.csproj"
OUTPUT="$ROOT/Mirage/build/SteamService"
DESTINATION="$APP/Contents/Resources/SteamService"
DOTNET_EXECUTABLE="$(python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' "$(command -v dotnet)")"
DOTNET_ROOT="$(dirname "$DOTNET_EXECUTABLE")"

[ -f "$DOTNET_ROOT/LICENSE.txt" ] || { echo "[steam-service] .NET license is unavailable" >&2; exit 1; }
[ -f "$DOTNET_ROOT/ThirdPartyNotices.txt" ] || { echo "[steam-service] .NET third-party notices are unavailable" >&2; exit 1; }

PRIVATE_BUNDLE="${MIRAGE_DIRECT_WORKSHOP_BUNDLE:-$ROOT/../MirageDirectWorkshopPrivate/dist}"
PRIVATE_ASSEMBLY=""
if [ -n "${MIRAGE_DIRECT_WORKSHOP_BUNDLE:-}" ] && [ ! -f "$PRIVATE_BUNDLE/MirageDirectWorkshop.dll" ]; then
    echo "[direct-workshop] Configured private bundle is missing" >&2
    exit 1
fi
if [ -f "$PRIVATE_BUNDLE/MirageDirectWorkshop.dll" ]; then
    PRIVATE_ASSEMBLY="$PRIVATE_BUNDLE/MirageDirectWorkshop.dll"
fi

rm -rf "$DESTINATION"
mkdir -p "$DESTINATION/Licenses"

publish_architecture() {
    local architecture="$1"
    local runtime="$2"
    local architecture_destination="$DESTINATION/$architecture"
    local direct_workshop_options=()
    if [ -n "$PRIVATE_ASSEMBLY" ]; then
        direct_workshop_options=(-p:MirageDirectWorkshopAssembly="$PRIVATE_ASSEMBLY")
    fi
    rm -rf "$OUTPUT/$runtime"
    mkdir -p "$OUTPUT"
    env -u ASSEMBLY_NAME -u PRODUCT_NAME -u PROJECT_NAME -u TARGET_NAME \
        -u TARGETNAME -u EXECUTABLE_NAME -u FULL_PRODUCT_NAME -u WRAPPER_NAME \
        dotnet publish "$PROJECT" -c Release -f net10.0 -r "$runtime" \
        --self-contained true \
        -p:NuGetLockFilePath="$OUTPUT/$runtime.packages.lock.json" \
        -p:AssemblyName=MirageSteamService \
        -p:TargetName=MirageSteamService \
        -p:PublishSingleFile=true \
        -p:EnableCompressionInSingleFile=true \
        -p:IncludeNativeLibrariesForSelfExtract=false \
        -p:PublishTrimmed=true \
        -p:TrimMode=partial \
        -p:_DefaultValueAttributeSupport=true \
        -p:_AggressiveAttributeTrimming=false \
        -p:JsonSerializerIsReflectionEnabledByDefault=true \
        -p:DebuggerSupport=false \
        -p:EnableUnsafeBinaryFormatterSerialization=false \
        -p:EventSourceSupport=false \
        -p:HttpActivityPropagationSupport=false \
        -p:MetadataUpdaterSupport=false \
        -p:MetricsSupport=false \
        -p:UseSystemResourceKeys=false \
        -p:DebugType=None \
        -p:DebugSymbols=false \
        ${direct_workshop_options[@]+"${direct_workshop_options[@]}"} \
        -o "$OUTPUT/$runtime"
    mkdir -p "$architecture_destination"
    cp -f "$OUTPUT/$runtime/MirageSteamService" "$architecture_destination/MirageSteamService"
    chmod +x "$architecture_destination/MirageSteamService"
    file "$architecture_destination/MirageSteamService" | grep -q "$architecture" || {
        echo "[steam-service] MirageSteamService architecture does not match $architecture" >&2
        exit 1
    }
    if [ "$(uname -m)" = "$architecture" ]; then
        DOTNET_EnableDiagnostics=0 "$architecture_destination/MirageSteamService" --self-check || {
            echo "[steam-service] MirageSteamService self-check failed for $architecture" >&2
            exit 1
        }
    fi
}

published=0
for architecture in $ARCHITECTURES; do
    case "$architecture" in
        arm64)
            publish_architecture arm64 osx-arm64
            published=1
            ;;
        x86_64)
            publish_architecture x86_64 osx-x64
            published=1
            ;;
        *)
            echo "[steam-service] Unsupported architecture: $architecture" >&2
            exit 1
            ;;
    esac
done

if [ "$published" -ne 1 ]; then
    echo "[steam-service] No supported architecture was provided" >&2
    exit 1
fi

cp -f "$ROOT/SteamService/Licenses/LGPL-2.1.txt" "$DESTINATION/Licenses/LGPL-2.1.txt"
cp -f "$ROOT/SteamService/Licenses/SteamKit2-NOTICE.txt" "$DESTINATION/Licenses/SteamKit2-NOTICE.txt"
cp -f "$ROOT/SteamService/Licenses/DepotDownloader-NOTICE.txt" "$DESTINATION/Licenses/DepotDownloader-NOTICE.txt"
cp -f "$DOTNET_ROOT/LICENSE.txt" "$DESTINATION/Licenses/dotnet-LICENSE.txt"
cp -f "$DOTNET_ROOT/ThirdPartyNotices.txt" "$DESTINATION/Licenses/dotnet-ThirdPartyNotices.txt"

PRIVATE_DESTINATION="$APP/Contents/Resources/DirectWorkshop"
rm -rf "$PRIVATE_DESTINATION"
if [ -n "$PRIVATE_ASSEMBLY" ]; then
    mkdir -p "$PRIVATE_DESTINATION"
    cp -f "$PRIVATE_BUNDLE/MirageDirectWorkshop.dll" "$PRIVATE_DESTINATION/"
    for metadata in MirageDirectWorkshop.deps.json MirageDirectWorkshop.runtimeconfig.json; do
        if [ -f "$PRIVATE_BUNDLE/$metadata" ]; then
            cp -f "$PRIVATE_BUNDLE/$metadata" "$PRIVATE_DESTINATION/"
        fi
    done
    if [ -d "$PRIVATE_BUNDLE/Licenses" ]; then
        cp -R "$PRIVATE_BUNDLE/Licenses" "$PRIVATE_DESTINATION/Licenses"
    fi
    if find "$PRIVATE_DESTINATION" \( -name '*.cs' -o -name '*.pem' -o -name '*.pdb' -o -name '*private*' \) | grep -q .; then
        echo "[direct-workshop] Private bundle contains source or signing material" >&2
        exit 1
    fi
fi

python3 "$ROOT/Mirage/scripts/bundle_editor_support.py" "$APP" "$ROOT" "$ARCHITECTURES"
