#!/bin/bash
# mk.sh <job> <v>: builds AppKit through the job runner and pins it as v<v>
W=$LOGICBRIDGE/work; J=$W/r67/jobs; cd $W/r533/appkit
cp $J/924_r533_appkit.done $J/$1_r533_appkit.ps1; for i in $(seq 1 110); do [ -e $J/$1_r533_appkit.done ] && break; sleep 1; done
iconv -f utf-16le -t utf-8 -c $J/$1_r533_appkit.log | tr -d '\r' > $HOME/mk.log; if grep -q "^EXIT 0" $HOME/mk.log; then bash fix.sh $2; else grep "error:\|Assert\|added\|undefined" $HOME/mk.log | cut -c1-300; exit 1; fi
