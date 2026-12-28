. "$PSScriptRoot/local-env.ps1"
$ErrorActionPreference='Stop'
$r=$PSScriptRoot
$t="$r\stage"
$env:PYTHONPATH="$r\..\..\r69\py;$r\..\..\zig"
$env:MSYS2_ARG_CONV_EXCL='-Wl,'

Push-Location $t
try {
 & 'C:\Program Files\Git\bin\bash.exe' -c 'function python3() { python "$@"; }; export -f python3; TMPDIR="$PWD/tmp" bash swift/link_swiftui.sh'
 if($LASTEXITCODE){throw 'link'}
} finally { Pop-Location }
$f='prefix-objc4/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI'
$old=python scripts/exports.py "$r/before/SwiftUI"
$new=python scripts/exports.py "$t/$f"
if(!$old -or !$new){throw 'exports'}
$set=[Collections.Generic.HashSet[string]]::new([string[]]$new)
$lost=@($old|Where-Object {!$set.Contains($_)})
"old=$($old.Count) new=$($new.Count) lost=$($lost.Count)"
if($lost){$lost|Select-Object -First 8;throw 'lost'}
$new|Select-String 'NSHostingViewC5coder04rootD0|9AnimationV6easeIn|9AnimationV5delay|9UnitCurveV9easeInOut|7BindingV9animation'
