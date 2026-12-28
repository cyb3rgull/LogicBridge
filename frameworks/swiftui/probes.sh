# probes.sh <job> [probe…]: the SwiftUI probes of R505/R526 with the SwiftUI linked last, against R526 v5
W=$LOGICBRIDGE/work; J=$W/r67/jobs; n=$1; shift
cat > $J/${n}_probes.ps1 <<PS
\$env:PYTHONUTF8='1'
Set-Location "\$env:LOGICBRIDGE\work\r537\swift"
python run_probes.py $@ 2>&1; "exit \$LASTEXITCODE"
PS
for i in $(seq 1 85); do [ -f $J/${n}_probes.done ] && break; sleep 2; done; iconv -f utf-16le -t utf-8 -c $J/${n}_probes.log | grep -a "^[a-z0-9_]*_probe \|^exit\|rror"
