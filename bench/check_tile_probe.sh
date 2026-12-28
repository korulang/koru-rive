set -e
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
xcrun metal -fno-fast-math -ffp-contract=off rive/metal/tiles.metal -o $D/tiles.metallib
clang -fobjc-arc -c rive/metal/tiles.m -o $D/tiles.o
zig build-exe -lc -framework Metal -framework Foundation -lobjc $D/tiles.o --dep tiles.metallib -Mroot=rive/tile_probe.zig -Mtiles.metallib=$D/tiles.metallib -femit-bin=$D/probe-bin
$D/probe-bin
