#!/bin/sh
# Runs the reproducer many times, each in a fresh process with an empty file cache, and counts the crashes.
#
#   run.sh [runs] [threads] [--workaround]     defaults: 200 runs, 8 threads
#
# Without --workaround, the first crash is then caught once more under gdb, for its stack.
runs=${1:-200}
threads=${2:-8}
mode=${3:-}
cache=/tmp/opcache-file-cache
export REPRO_SCRIPTS=/tmp/scripts

mkdir -p "$REPRO_SCRIPTS"
i=0
while [ "$i" -lt "$threads" ]; do
    printf '<?php\nfunction f%d(int $x): int { return $x * %d; }\nforeach ([1, 2, 3] as $v) { f%d($v); }\n' \
        "$i" "$i" "$i" > "$REPRO_SCRIPTS/script$i.php"
    i=$((i + 1))
done

crashed=0
codes=""
run=1
while [ "$run" -le "$runs" ]; do
    rm -rf "$cache" && mkdir -p "$cache"
    ./repro "$threads" $mode
    code=$?
    if [ "$code" -ne 0 ]; then
        crashed=$((crashed + 1))
        codes="$codes $code"
    fi
    run=$((run + 1))
done
stored=$(find "$cache" -name '*.bin' | wc -l)

echo "PHP $(/opt/php/bin/php-config --version) ZTS, $threads threads, $runs runs, ${mode:-no workaround}:" \
    "$crashed crashed${codes:+ (exit codes:$codes)}"
echo "the last run stored $stored of $threads scripts in the file cache (OPcache at work)"
if [ "$stored" -eq 0 ]; then
    echo "OPcache stored nothing: the runs did not test the file cache" >&2
    exit 3
fi

if [ "$crashed" -gt 0 ] && [ -z "$mode" ]; then
    echo "a crash under gdb:"
    try=1
    while [ "$try" -le 500 ]; do
        rm -rf "$cache" && mkdir -p "$cache"
        out=$(gdb -q -batch -ex run -ex 'bt 10' --args ./repro "$threads" 2>&1)
        case "$out" in
        *SIGSEGV*)
            echo "$out" | sed -n '/SIGSEGV/,$p'
            break
            ;;
        esac
        try=$((try + 1))
    done
    [ "$try" -gt 500 ] && echo "(no crash in 500 tries under gdb: it slows the threads)"
fi
[ "$crashed" -eq 0 ]
