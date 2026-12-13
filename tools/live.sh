#!/usr/bin/env bash
# Run from the repository root inside the dev shell.
set -eu

mkdir -p .zig-cache
dir=$(mktemp -d .zig-cache/live.XXXXXXXX)
cleanup() {
    if [[ -n ${watcher:-} ]]; then
        kill "$watcher" 2>/dev/null || true
        wait "$watcher" 2>/dev/null || true
    fi
    rm -rf "$dir"
}
trap cleanup EXIT

host_sources() {
    for file in build.zig build.zig.zon src/* shaders/*; do
        case $file in
            src/scene.zig|src/font.zig|src/*test*.zig) continue ;;
        esac
        echo "$file"
    done | xargs cksum
}

# Compile each replacement against the same world and frame definitions as
# the executable, even if the developer edits those files during play.
host=$(host_sources)
cp src/{frame,board,sim,terrain,economy,scene,font}.zig "$dir/"
zig build --prefix "$dir"
if [[ $(host_sources) != "$host" ]]; then
    echo 'Host changed during the build. Run tools/live.sh again.' >&2
    exit 1
fi

watch() {
    echo 'Live: src/scene.zig and src/font.zig. Restart for other changes.'
    while sleep 0.3; do
        current=$(host_sources)
        if [[ $current != "$host" ]]; then
            echo 'Host changed. Restart to apply it. Live drawing still uses the original host.' >&2
            host=$current
        fi
        if cmp -s src/scene.zig "$dir/scene.zig" && cmp -s src/font.zig "$dir/font.zig"; then
            continue
        fi
        cp src/{scene,font}.zig "$dir/" || continue
        echo 'Building scene...'
        if zig build-lib "$dir/frame.zig" -dynamic -lc -femit-bin="$dir/next"; then
            mv -f "$dir/next" "$dir/ready"
        else
            echo 'Keeping previous scene. Save again after fixing the error.' >&2
        fi
    done
}

watch &
watcher=$!
MINI_FEVER_LIVE=$dir "$dir/bin/mini-fever"
