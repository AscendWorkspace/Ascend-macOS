# Sourced by the app build and the Live Activity tests. Older Xcodes still
# compile the macOS 13 client, but cannot build the optional 27.3 extension.
ascend_has_live_activity_sdk() {
    version=$(xcrun --sdk macosx --show-sdk-version) || return 1
    printf '%s\n' "$version" | awk -F. '($1 > 27 || ($1 == 27 && $2 >= 3)) { found = 1 } END { exit !found }'
}
