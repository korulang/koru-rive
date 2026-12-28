# Run from repository root with a tiles build directory as the argument.
# Direct verb probes have their own paint order, independent of that asset.
set -eu
D=$(mktemp -d)
trap 'rm -r "$D"' EXIT
ln -s "$PWD/rive" "$D/rive"
xcrun metal -fno-fast-math -ffp-contract=off rive/metal/tiles.metal -o "$D/tiles.metallib"
clang -fobjc-arc -c rive/metal/tiles.m -o "$D/tiles.o"
cat "$1/output_emitted.zig" > "$D/check.zig"
sed -e '/sw.frame_begin_event.handler/a\
        sw.tilePlan.layout = null;
' -e 's/sw.swFrame().resolve()/sw.resolveHeadless()/g' -e 's/frame.resolve()/sw.resolveHeadless()/g' bench/sw_effects.zig >> "$D/check.zig"
zig test -lc -framework Metal -framework Foundation -lobjc "$D/tiles.o" --test-filter sw_probe \
    --dep tiles.metallib -Mroot="$D/check.zig" -Mtiles.metallib="$D/tiles.metallib"
