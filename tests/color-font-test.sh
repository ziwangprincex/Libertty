#!/bin/zsh
# force-theme-palette, font-synthetic-style and window-colorspace in
# snapshots' pixels: text a program colors itself (24-bit, 256 colors) takes
# the nearest of the theme's colors while the theme's own and backgrounds
# keep theirs; Monaco (no bold or italic of its own) draws bold heavier and
# italic slanted unless it's turned off; a display-p3 snapshot holds the
# same values, tagged Display P3.
# Prints "color-font: all passed".
#   tests/color-font-test.sh LIBERTTY_BINARY OUTDIR
set -u
L=$1 OUT=$2
fails=0
ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1"; (( fails++ )); }
# Cells are 16×35 px at 13 pt, 20 px of padding at the left and 12 above:
# the middle of column N is at x = 28 + 16 N, y = 29. A full block fills its
# cell in the text's color, so its middle pixel is that color exactly.
colors() {  # NAME FORCE TEXT → the middle pixels of columns 0–5
  $L --snapshot $OUT/force-palette-$1.png --cols 8 --rows 2 --font-size 13 --set window-padding-x=10 \
    --set window-padding-y=6 --set force-theme-palette=$2 --pixels "28,29;44,29;60,29;76,29;92,29;108,29" \
    -- "printf '\033[?25l$3'; sleep 0.2" | awk '/^pixel/ { print $3 }'
}
B='█'
# Columns: 24-bit red, palette 196 (xterm's red), the theme's red (1) and
# bright red (9), a 24-bit background behind a space, the theme's text color.
row="\033[38;2;250;20;20m$B\033[38;5;196m$B\033[38;5;1m$B\033[38;5;9m$B\033[0;48;2;250;20;20m \033[0m$B"
off=("${(@f)$(colors off false $row)}") on=("${(@f)$(colors on true $row)}")
[[ ${off[1]} == "#fa1414" ]] && ok "force-theme-palette off: 24-bit text as asked" || bad "force-theme-palette off: ${off[1]}, not #fa1414"
[[ ${on[1]} == ${on[3]} || ${on[1]} == ${on[4]} ]] && ok "force-theme-palette: 24-bit red is the theme's red (${on[1]})" \
  || bad "force-theme-palette: 24-bit red ${on[1]}, not the theme's ${on[3]} or ${on[4]}"
[[ ${on[2]} == ${on[3]} || ${on[2]} == ${on[4]} ]] && [[ ${off[2]} != ${on[2]} ]] \
  && ok "force-theme-palette: palette 196 is the theme's red (${on[2]})" || bad "force-theme-palette: palette 196 ${off[2]} → ${on[2]}"
[[ ${on[3]} == ${off[3]} && ${on[4]} == ${off[4]} && ${on[6]} == ${off[6]} ]] \
  && ok "force-theme-palette: the theme's own colors stay" || bad "force-theme-palette changed the theme's colors: ${off[3,6]} → ${on[3,6]}"
[[ ${on[5]} == "#fa1414" ]] && ok "force-theme-palette: backgrounds stay as asked" || bad "force-theme-palette: the background ${on[5]}, not #fa1414"

# font-synthetic-style with Monaco, which has no bold or italic face.
points=""
for y in {14..46..2}; do for x in {20..84..2}; do points="$points;$x,$y"; done; done
ink() {  # NAME SYNTHETIC SGR → the row's pixels, one a line
  $L --snapshot $OUT/synthetic-$1.png --cols 6 --rows 2 --font-size 13 --set window-padding-x=10 --set window-padding-y=6 \
    --set font-family=Monaco --set font-synthetic-style=$2 --pixels ${points#;} -- "printf '\033[?25l\033[$3mllll'; sleep 0.2" \
    | awk '/^pixel/ { print $3 }'
}
bright() { python3 -I -c "import sys; print(sum(1 for l in sys.stdin if int(l.strip()[1:3], 16) > 100))"; }
regular=$(ink regular true 0) bold=$(ink bold true 1) plainbold=$(ink bold-off false 1)
italic=$(ink italic true 3) plainitalic=$(ink italic-off false 3)
rb=$(print -r -- $regular | bright) bb=$(print -r -- $bold | bright) pb=$(print -r -- $plainbold | bright)
(( bb > rb )) && ok "font-synthetic-style: Monaco's bold drawn heavier ($rb → $bb bright points)" || bad "font-synthetic-style: bold $rb → $bb"
[[ $plainbold == $regular ]] && ok "font-synthetic-style = false: bold as regular" || bad "font-synthetic-style = false: bold differs ($rb → $pb)"
[[ $italic != $regular ]] && ok "font-synthetic-style: Monaco's italic slanted" || bad "font-synthetic-style: italic looks regular"
[[ $plainitalic == $regular ]] && ok "font-synthetic-style = false: italic upright" || bad "font-synthetic-style = false: italic differs"
# Slanted: the strokes' ink sits further right at the top of the cell than at the bottom.
lean() {  # PIXELS → mean x of bright ink in the top third minus in the bottom third
  print -r -- $1 | python3 -I -c "
import sys
vals = [l.strip() for l in sys.stdin if l.strip()]
# As the points were given: a row at a time.
pts = [(x, y) for y in range(14, 47, 2) for x in range(20, 85, 2)]
top = [x for (x, y), v in zip(pts, vals) if int(v[1:3], 16) > 100 and y < 24]
low = [x for (x, y), v in zip(pts, vals) if int(v[1:3], 16) > 100 and y > 34]
print(round(sum(top) / max(len(top), 1) - sum(low) / max(len(low), 1)))"
}
(( $(lean $italic) > $(lean $regular) )) && ok "font-synthetic-style: the italic leans right ($(lean $regular) → $(lean $italic) px)" \
  || bad "font-synthetic-style: the italic doesn't lean ($(lean $regular) → $(lean $italic))"

# window-colorspace: the same values, the image tagged Display P3.
space() {  # COLORSPACE → its profile, then the middle pixel of a 24-bit red block
  $L --snapshot $OUT/colorspace-$1.png --cols 4 --rows 2 --font-size 13 --set window-padding-x=10 \
    --set window-padding-y=6 --set window-colorspace=$1 --pixels 28,29 -- "printf '\033[?25l\033[38;2;250;20;20m$B'; sleep 0.2" \
    | awk '/^pixel/ { print $3 }'
  sips -g profile $OUT/colorspace-$1.png | awk -F': ' '/profile/ { print $2 }'
}
srgb=("${(@f)$(space srgb)}") p3=("${(@f)$(space display-p3)}")
[[ ${srgb[1]} == "#fa1414" && ${p3[1]} == "#fa1414" ]] && ok "window-colorspace: the same values either way" \
  || bad "window-colorspace: ${srgb[1]} and ${p3[1]}, not #fa1414"
[[ ${srgb[2]} == sRGB* && ${p3[2]} == "Display P3" ]] && ok "window-colorspace: tagged ${srgb[2]} / ${p3[2]}" \
  || bad "window-colorspace: tagged ${srgb[2]} / ${p3[2]}"
(( fails == 0 )) && echo "color-font: all passed"
