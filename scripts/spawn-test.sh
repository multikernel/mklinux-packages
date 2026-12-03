#!/bin/bash
# Usage: spawn-test.sh <x86_64|arm64> <kernel image>
# Boots the kernel under QEMU as a multikernel host and has it spawn a
# second instance of itself with kerf. Passes when the spawn reports on
# its mktty console that it is up on its two CPUs. Needs docker and a
# static busybox of the kernel's architecture in PATH.
set -euo pipefail

arch=$1
image=$(realpath "$2")
marker="spawn-test: spawn is up"
kerf=${KERF_REF:-main}

case $arch in
x86_64)	qemu=(qemu-system-x86_64 -cpu max); console=ttyS0 ;;
arm64)	qemu=(qemu-system-aarch64 -machine virt,gic-version=3 -cpu neoverse-n1); console="ttyAMA0 nokaslr" ;;
*)	echo "unknown arch: $arch" >&2; exit 1 ;;
esac

work=$(mktemp -d)
trap 'sudo rm -rf "$work"' EXIT

# The spawn's initramfs: say hello on the console and stay up.
mkdir -p "$work/spawn/bin" "$work/spawn/proc" "$work/spawn/dev"
cp "$(command -v busybox)" "$work/spawn/bin/busybox"
cat > "$work/spawn/init" <<'EOF'
#!/bin/busybox sh
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t devtmpfs dev /dev
echo "spawn: up cpus=$(/bin/busybox grep -c ^processor /proc/cpuinfo)" > /dev/kmsg
while :; do /bin/busybox sleep 60; done
EOF
chmod +x "$work/spawn/init"
(cd "$work/spawn" && find . | cpio -o -H newc --quiet) > "$work/spawn.cpio"

# The host's root filesystem: Debian with kerf.
cid=$(docker create python:3.12-slim sh -c "
	set -e
	apt-get update -q
	apt-get install -y -q --no-install-recommends git make gcc libc6-dev musl-tools \
		linux-libc-dev kmod libudev1 busybox-static
	pip install --no-cache-dir 'git+https://github.com/multikernel/kerf@$kerf'
	apt-get purge -y -q git gcc libc6-dev musl-tools linux-libc-dev
	apt-get autoremove -y -q
	rm -rf /var/lib/apt/lists/* /usr/share/doc /usr/share/man
")
docker start -a "$cid" > "$work/docker.log" 2>&1 || { tail -40 "$work/docker.log" >&2; exit 1; }
mkdir "$work/root"
docker export "$cid" | sudo tar -x -C "$work/root"
docker rm "$cid" > /dev/null

sudo mkdir -p "$work/root/boot"
sudo cp "$image" "$work/root/boot/kernel"
sudo cp "$work/spawn.cpio" "$work/root/boot/spawn.cpio"
sudo tee "$work/root/init" > /dev/null <<EOF
#!/bin/sh
export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
poweroff() { busybox poweroff -f; }
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs dev /dev
exec > /dev/console 2>&1
mount -t tmpfs tmp /tmp
mount -t multikernel none /sys/fs/multikernel

run() { echo "+ \$*"; "\$@" || { echo "spawn-test: \$1 \$2 failed"; poweroff -f; }; }

kerf cpus
ids=\$(kerf cpus | awk 'NR > 1 { print \$2 }' | tail -2 | paste -sd,)
echo "spawn-test: pool CPUs \$ids"
run kerf init --cpus="\$ids" --memory=1GB --devices=none
run kerf create test --cpus="\$ids" --memory=768MB
run kerf load test --kernel=/boot/kernel --initrd=/boot/spawn.cpio --cmdline="console=mktty0 rdinit=/init"
id=\$(cat /sys/fs/multikernel/instances/test/id)
python3 -c '
import os, sys
tty = os.open("/dev/mktty", os.O_RDWR)
os.write(tty, (sys.argv[1] + "\n").encode())
with open("/tmp/spawn.log", "ab", buffering=0) as log:
    while True:
        log.write(os.read(tty, 4096).replace(b"\r", b""))
' \$id &
: > /tmp/spawn.log
run kerf start test

n=0
while [ \$n -lt \${SPAWN_TIMEOUT:-180} ] && ! grep -q 'spawn: up cpus=2' /tmp/spawn.log; do
	sleep 1; n=\$((n + 1))
done
echo "---- spawn console ----"
cat /tmp/spawn.log
echo "---- instance: \$(cat /sys/fs/multikernel/instances/test/status) ----"
grep -q 'spawn: up cpus=2' /tmp/spawn.log && echo "$marker"
poweroff -f
EOF
sudo chmod +x "$work/root/init"
(cd "$work/root" && sudo find . | sudo cpio -o -H newc --quiet) | gzip -1 > "$work/initrd.cpio.gz"

timeout "${BOOT_TIMEOUT:-1200}" "${qemu[@]}" -accel kvm -accel tcg -smp 4 -m 6G \
	-nographic -no-reboot -nic none \
	-kernel "$image" -initrd "$work/initrd.cpio.gz" \
	-append "console=$console panic=-1" < /dev/null | tee "$work/console.log" || true

status=0
grep -qF "$marker" "$work/console.log" || { echo "FAIL: no \"$marker\" on the console" >&2; status=1; }
if grep -E -i "Call trace|BUG:|Kernel panic" "$work/console.log" >&2; then
	echo "FAIL: a kernel complained" >&2
	status=1
fi
exit $status
