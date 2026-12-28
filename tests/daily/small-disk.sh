# Start on a bounded, disposable disk. The offline metadata tests below
# require the 1 GiB ext4 template used by the guest pressure test.
set -eu
. "$(dirname "$0")/lab.sh"
"$vial" stop
test ! -L "$lab/.vial"
mv "$lab/.vial/data.img" "$lab/unused"
cp -c build/empty.ext4 "$lab/.vial/data.img"
test "$(stat -f %z "$lab/.vial/data.img")" = 1073741824
start_lab
if [ -n "${LAB_IMAGES:-}" ]; then d load -i "$LAB_IMAGES"; fi
