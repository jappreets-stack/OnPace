#!/bin/zsh
# Takes the raw simulator screenshots the App Store slides and the website are built from.
cd "$(dirname "$0")/../.."
P=A43E3AF4-83FA-49C5-AD48-ABD5F73CF10F; PB=com.jappreets.onpace
W=E07A5075-2858-400A-80A9-353C80909412; WB=com.jappreets.onpace.watchkitapp
OUT=AppStore/raw
LOOK='{"skin":"tan","hair":"longCurly","hairColor":"darkBrown","beard":"none","glasses":"none","body":"curvy","lashes":true,"lips":"pink","bottoms":"skort","top":"sportsTop","hat":"navy","main":"teal","accent":"white","letter":"L"}'
CP=$(xcrun simctl get_app_container $P $PB data)/Library/Preferences/$PB
G=$(xcrun simctl get_app_container $W $WB groups | awk '{print $2}')/Library/Preferences/group.com.jappreets.onpace
xcrun simctl terminate $P $PB >/dev/null 2>&1
xcrun simctl spawn $P defaults write "$CP" look -string "$LOOK"; xcrun simctl spawn $P defaults write "$CP" avatar -string golfer
xcrun simctl spawn $P defaults write "$CP" roundStart -float 0
xcrun simctl status_bar $P override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
pshot(){ local name=$1; shift; local t
  for t in 3.5 5 7; do xcrun simctl launch --terminate-running-process $P $PB "$@" >/dev/null 2>&1; sleep $t; xcrun simctl io $P screenshot $OUT/phone/$name.png >/dev/null 2>&1
    [ $(stat -f %z $OUT/phone/$name.png) -gt 150000 ] && return; echo "RETRY $name"; done; echo "BLANK $name"; }
for ap in light dark; do xcrun simctl ui $P appearance $ap; sleep 4
  for n in 6400 1100 12345; do
    pshot minimal_${n}_$ap -demoSteps $n -appStyle minimal
    pshot retro16_${n}_$ap -demoSteps $n -appStyle retro16
  done
  for pal in peach butter matcha mint rain lilac dusk fall; do pshot cozy-${pal}_6400_$ap -demoSteps 6400 -appStyle cozy -cozyPalette $pal; done
  pshot cozy-lilac_1100_$ap -demoSteps 1100 -appStyle cozy -cozyPalette lilac
  pshot history_minimal_$ap -demoSteps 6400 -appStyle minimal -startTab history
  pshot history_cozy-lilac_$ap -demoSteps 6400 -appStyle cozy -cozyPalette lilac -startTab history
done
xcrun simctl ui $P appearance light
xcrun simctl terminate $W $WB >/dev/null 2>&1; sleep 0.5
xcrun simctl spawn $W defaults write "$G" look -string "$LOOK"; xcrun simctl spawn $W defaults write "$G" avatar -string golfer
xcrun simctl status_bar $W override --time "9:41" 2>/dev/null
wshot(){ local name=$1; shift
  xcrun simctl launch --terminate-running-process $W $WB "$@" >/dev/null 2>&1; sleep 4; xcrun simctl io $W screenshot $OUT/watch/$name.png >/dev/null 2>&1; }
for red in off always; do
  wshot minimal_6400_$red -demoSteps 6400 -appStyle minimal -nightRedMode $red
  wshot minimal_1100_$red -demoSteps 1100 -appStyle minimal -nightRedMode $red
  wshot retro16_6400_$red -demoSteps 6400 -appStyle retro16 -nightRedMode $red
  for pal in peach lilac mint dusk fall; do wshot cozy-${pal}_6400_$red -demoSteps 6400 -appStyle cozy -cozyPalette $pal -nightRedMode $red; done
  for pg in 1 2 3 4; do wshot minimal_page${pg}_$red -demoSteps 6400 -appStyle minimal -nightRedMode $red -startPage $pg; done
done
ls $OUT/phone | wc -l; ls $OUT/watch | wc -l
