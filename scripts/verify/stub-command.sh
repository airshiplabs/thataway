#!/bin/sh
# Usage: stub-command.sh <directory> <exit status>
# A fake command connection for the end-to-end checks. Saves the prompt from
# stdin to <directory>/NNN.stdin.txt, the value of $WIELD_IMAGE to
# NNN.image-path.txt, and a copy of that screenshot to NNN.image.png.
# With exit status 0 it prints a reply in three pieces. With any other
# status it prints a line on stderr and exits with that status.
set -eu

directory=$1
status=$2

mkdir -p "$directory"
set -- "$directory"/*.stdin.txt
[ -e "$1" ] || set --
number=$(printf '%03d' $(($# + 1)))

cat > "${directory}/${number}.stdin.part"
printf '%s' "${WIELD_IMAGE:-}" > "${directory}/${number}.image-path.txt"
if [ -n "${WIELD_IMAGE:-}" ]; then
    cp "$WIELD_IMAGE" "${directory}/${number}.image.png"
fi
mv "${directory}/${number}.stdin.part" "${directory}/${number}.stdin.txt"

if [ "$status" -ne 0 ]; then
    echo "stub command failed on purpose" >&2
    exit "$status"
fi

for piece in "Command stub " "reply ${number}: " "prompt received."; do
    printf '%s' "$piece"
    sleep 0.15
done
