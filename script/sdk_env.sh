#!/bin/bash
if [[ -z "${SDKROOT:-}" ]]; then
    HARBOR_DEFAULT_SDK="$(xcrun --sdk macosx --show-sdk-path)"
    if [[ "$(xcrun --sdk macosx --show-sdk-version)" == 27.* && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]]; then
        export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
    else
        export SDKROOT="$HARBOR_DEFAULT_SDK"
    fi
fi
