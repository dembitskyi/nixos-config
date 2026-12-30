#!/usr/bin/env bash

tmp_dir=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/cliphist-previews.XXXXXX") || exit 1

trap 'rm -rf "$tmp_dir"' EXIT

read -r -d '' gawk_prog <<EOF
/^[0-9]+\s<meta http-equiv=/ { next }
/^[0-9]+\s<img/ { next }
match(\$0, /^([0-9]+)\s(\[\[\s)?binary.*(jpg|jpeg|png|bmp)/, grp) {
    system("cliphist decode " grp[1] " > " tmp_dir "/" grp[1] "." grp[3])
    print \$0"\0icon\x1f"tmp_dir"/"grp[1]"."grp[3]
    next
}
1
EOF

result=$(cliphist list | gawk -v tmp_dir="$tmp_dir" "$gawk_prog" | fuzzel --dmenu)

[ -n "$result" ] || exit 0

# Left to guess, wl-copy asks xdg-mime, which takes text starting with "module",
# "class" or "def" for Ruby and then offers no text type that apps can paste.
if [[ ${result#*$'\t'} == '[[ binary data '* ]]; then
  cliphist decode <<<"$result" | wl-copy
else
  cliphist decode <<<"$result" | wl-copy --type text/plain
fi
