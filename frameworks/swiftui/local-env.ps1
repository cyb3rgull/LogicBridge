$env:TEMP="$PSScriptRoot/tmp"
$env:TMP=$env:TEMP
$env:ZIG_GLOBAL_CACHE_DIR="$PSScriptRoot/cache/zig-global"
$env:ZIG_LOCAL_CACHE_DIR="$PSScriptRoot/cache/zig-local"
$env:PYTHONDONTWRITEBYTECODE='1'