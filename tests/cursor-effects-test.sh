#!/bin/zsh
# The cursor and the selection in snapshots' pixels: cursor-style-force
# keeps the configured shape when a program asks for a bar;
# selection-round-corners rounds the selection's outer corners and fills its
# inner ones; copy-shine brightens the selection while it plays; each
# cursor-trail-style draws something behind (or round) a jump, and nothing
# once its time is up.
# Prints "cursor-effects: all passed".
#   tests/cursor-effects-test.sh LIBERTTY_BINARY OUTDIR
set -u
L=$1 OUT=$2
fails=0
ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1"; (( fails++ )); }
# Cells are 16×31 px at 13 pt (2×), the grid 20 px from the left and 12 from the top.
snap() {  # NAME POINTS FLAGS... -- COMMAND → the points' colors, a line each
  local name=$1 points=$2; shift 2
  $L --snapshot $OUT/cursor-$name.png --font-size 13 --set window-padding-x=10 --set window-padding-y=6 \
    --pixels "5,5;$points" "$@" | awk '/^pixel/ { print $3 }'
}
# How many of the colors (after the first, the padding's) aren't the padding's.
inked() { awk 'NR == 1 { bg = $0; next } $0 != bg { n++ } END { print n + 0 }'; }
# The brightest of the colors after the first, as R+G+B.
brightest() { python3 -I -c "import sys; l=[x.strip() for x in sys.stdin][1:]; print(max(sum(int(c[i:i+2], 16) for i in (1, 3, 5)) for c in l))"; }

# cursor-style-force: a program asks for a bar (DECSCUSR 6); the cell's right half shows the block only when forced.
cell="30,27;34,20;34,34"
[[ $(snap bar "$cell" --cols 10 --rows 2 -- "printf '\033[6 q'; sleep 0.2" | inked) == 0 ]] \
  && ok "a program's bar: the cell's right half is empty" || bad "the program's bar wasn't drawn as a bar"
[[ $(snap forced "$cell" --cols 10 --rows 2 --set cursor-style-force=true -- "printf '\033[6 q'; sleep 0.2" | inked) == 3 ]] \
  && ok "cursor-style-force: the block, though a program asked for a bar" || bad "cursor-style-force: not a block"

# selection-round-corners: the selection's top-left corner pixel (52,12)
# is cut off when rounded; its middle (60,27) is the selection's color either way.
round=$(snap round "52,12;60,27" --cols 10 --rows 2 --select 2,0-5,0 -- "printf '\033[?25l'; sleep 0.2")
square=$(snap square "52,12;60,27" --cols 10 --rows 2 --select 2,0-5,0 --set selection-round-corners=false -- "printf '\033[?25l'; sleep 0.2")
rr=(${(f)round}) sq=(${(f)square})
[[ $rr[2] == $rr[1] && $rr[3] != $rr[1] ]] && ok "selection-round-corners: the outer corner is round" || bad "rounded: corner ${rr[2]}, middle ${rr[3]}"
[[ $sq[2] == $sq[3] && $sq[3] != $sq[1] ]] && ok "selection-round-corners = false: the corner is square" || bad "square: corner ${sq[2]}, middle ${sq[3]}"
# Across two lines (from column 6 of the first to 8 of the second): the
# inner corner where the second row goes on left of the first, (115,42),
# is filled when rounded, and empty when square.
inner=$(snap inner "115,42" --cols 10 --rows 3 --select 6,0-8,1 -- "printf '\033[?25l'; sleep 0.2" | inked)
innerSquare=$(snap inner-square "115,42" --cols 10 --rows 3 --select 6,0-8,1 --set selection-round-corners=false -- "printf '\033[?25l'; sleep 0.2" | inked)
[[ $inner == 1 && $innerSquare == 0 ]] && ok "selection-round-corners: an inner corner is filled round" || bad "inner corner: rounded $inner, square $innerSquare"

# copy-shine: a quarter second into it, the selection's row is brighter than
# it was; with copy-shine off, as it was. (Reduce Motion turns it off: skipped.)
row=""; for x in {22..178..4}; do row="$row;$x,27"; done; row=${row#;}
text="printf '\033[?25l'; sleep 0.2"
if [[ $(defaults read com.apple.universalaccess reduceMotion 2> /dev/null) == 1 ]]; then
  ok "copy-shine: skipped (Reduce Motion is on)"
else
  plain=$(snap shine-none "$row" --cols 10 --rows 2 --select 0,0-9,1 -- "$text" | brightest)
  shone=$(snap shine "$row" --cols 10 --rows 2 --select 0,0-9,1 --shine-at 250 -- "$text" | brightest)
  off=$(snap shine-off "$row" --cols 10 --rows 2 --select 0,0-9,1 --shine-at 250 --set copy-shine=false -- "$text" | brightest)
  over=$(snap shine-over "$row" --cols 10 --rows 2 --select 0,0-9,1 --shine-at 600 -- "$text" | brightest)
  (( shone > plain + 60 )) && ok "copy-shine: the selection brightens ($plain → $shone)" || bad "copy-shine: $plain → $shone"
  (( off == plain )) && ok "copy-shine = false: nothing" || bad "copy-shine = false: $plain → $off"
  (( over == plain )) && ok "copy-shine: gone once it's played" || bad "copy-shine after its time: $plain → $over"
fi

# cursor-trail-style: the cursor jumps from column 2 to 25 of the second
# row; 40 ms on, the way between has the trail on it (ripple: round where it
# lands, above its cell), and a second on nothing at all.
way=""; for x in {84..404..8}; do way="$way;$x,58"; done; way=${way#;}
above=""; for y in {22..42}; do above="$above;428,$y"; done; above=${above#;}
jump="printf '\033[2;26H'; sleep 0.2"
if [[ $(defaults read com.apple.universalaccess reduceMotion 2> /dev/null) == 1 ]]; then
  ok "cursor-trail-style: skipped (Reduce Motion is on)"
else
  [[ $(snap trail-none "$way;$above" --cols 30 --rows 3 --effect-from 2,1 --effect-at 40 -- "$jump" | inked) == 0 ]] \
    && ok "cursor-trail off: nothing behind a jump" || bad "cursor-trail off drew something"
  for style in fade smear comet rainbow; do
    n=$(snap trail-$style "$way" --cols 30 --rows 3 --set cursor-trail=true --set cursor-trail-style=$style \
      --effect-from 2,1 --effect-at 40 -- "$jump" | inked)
    (( n >= 8 )) && ok "cursor-trail-style $style: drawn along the jump ($n of 41 points)" || bad "cursor-trail-style $style: $n points"
    after=$(snap trail-$style-after "$way" --cols 30 --rows 3 --set cursor-trail=true --set cursor-trail-style=$style \
      --effect-from 2,1 --effect-at 1000 -- "$jump" | inked)
    (( after == 0 )) && ok "cursor-trail-style $style: gone once it's played" || bad "cursor-trail-style $style after its time: $after points"
  done
  n=$(snap trail-ripple "$above" --cols 30 --rows 3 --set cursor-trail=true --set cursor-trail-style=ripple \
    --effect-from 2,1 --effect-at 40 -- "$jump" | inked)
  (( n >= 1 )) && ok "cursor-trail-style ripple: a ring round where it lands" || bad "cursor-trail-style ripple: nothing above the cell"
  after=$(snap trail-ripple-after "$above" --cols 30 --rows 3 --set cursor-trail=true --set cursor-trail-style=ripple \
    --effect-from 2,1 --effect-at 1000 -- "$jump" | inked)
  (( after == 0 )) && ok "cursor-trail-style ripple: gone once it's played" || bad "cursor-trail-style ripple after its time: $after points"
fi
(( fails == 0 )) && echo "cursor-effects: all passed"
