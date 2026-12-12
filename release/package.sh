#!/usr/bin/env bash
set -euo pipefail
root=$PWD
tree=${1:-HEAD}
version=$(bin/fhs --version | cut -d' ' -f2)
[[ "$version" == 0.3.0-rc.1 ]]
tc=FastHs-$version-linux-x86_64
fg=fhgrep-$version-linux-x86_64-v3
dest=$root/build/release/assets
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/$tc/bin" "$tmp/$fg" "$dest"
git archive "$tree" lib rt | tar -xf - -C "$tmp/$tc"
cp bin/{fhs,fhsi,fhsfmt,fhsls} "$tmp/$tc/bin/"
cp rt/{fastrt,parallel}.o "$tmp/$tc/rt/"
cp bench/build/grep/fhgrep "$tmp/$fg/"
copyright=bench/build/grep/sysroot/usr/share/doc/musl/copyright
if [[ ! -e $copyright ]]; then copyright=/usr/share/doc/musl/copyright; fi
cp -L "$copyright" "$tmp/$fg/musl-copyright.txt"
for d in "$tc" "$fg"; do
  cp LICENSE NOTICE /usr/share/common-licenses/Apache-2.0 "$tmp/$d/"
  tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 -C "$tmp" -cf - "$d" | gzip -n -9 > "$dest/$d.tar.gz"
done
cp bench/grep-results.json "$dest/"
cd "$dest"
sha256sum "$tc.tar.gz" "$fg.tar.gz" grep-results.json > SHA256SUMS
sha256sum -c SHA256SUMS
mkdir -p "$tmp/check"
cd "$tmp/check"
tar -xf "$dest/$tc.tar.gz"
tar -xf "$dest/$fg.tar.gz"
unset FASTHS_DIR FHS
export TMPDIR="$PWD"
for exe in fhs fhsi fhsfmt fhsls; do
  "$PWD/$tc/bin/$exe" --version | grep -F "$exe $version"
done
cp "$root/tests/ok/file_view.hs" .
"$PWD/$tc/bin/fhs" file_view.hs -o test_views
./test_views | cmp - "$root/tests/ok/file_view.out"
cp "$root/tests/ok/bytescan.hs" .
"$PWD/$tc/bin/fhs" bytescan.hs -o test_scan
./test_scan | cmp - "$root/tests/ok/bytescan.out"
printf 'Alpha\nalpha alpha\n' | "$PWD/$fg/fhgrep" -Fic alpha | grep -x 2
"$PWD/$fg/fhgrep" -j 4 -Fc abcd fasths_view.txt | grep -x 1
sha256sum "$fg/fhgrep"
