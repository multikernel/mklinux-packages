#!/bin/bash
# Usage: boot-test.sh <x86_64|arm64> <kernel image>
# Boots the kernel under QEMU on a busybox initramfs and checks that it
# comes up clean with the multikernel filesystem registered. Needs a
# static busybox of the kernel's architecture in PATH.
set -euo pipefail

arch=$1
image=$(realpath "$2")
marker="boot-test: multikernel present"

case $arch in
x86_64)	qemu=(qemu-system-x86_64); console=ttyS0 ;;
arm64)	qemu=(qemu-system-aarch64 -machine virt,gic-version=3); console=ttyAMA0 ;;
*)	echo "unknown arch: $arch" >&2; exit 1 ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/root/bin" "$work/root/sys"
cp "$(command -v busybox)" "$work/root/bin/busybox"
cat > "$work/root/init" <<EOF
#!/bin/busybox sh
/bin/busybox mount -t sysfs sysfs /sys
[ -d /sys/fs/multikernel ] && echo "$marker"
/bin/busybox poweroff -f
EOF
chmod +x "$work/root/init"
(cd "$work/root" && find . | cpio -o -H newc --quiet) > "$work/initrd.cpio"

# panic=-1 with -no-reboot makes a panic end the run instead of hanging it.
timeout "${BOOT_TIMEOUT:-600}" "${qemu[@]}" -accel kvm -accel tcg -cpu max -smp 2 -m 2G \
	-nographic -no-reboot -nic none \
	-kernel "$image" -initrd "$work/initrd.cpio" \
	-append "console=$console panic=-1" < /dev/null | tee "$work/console.log" || true

status=0
grep -qF "$marker" "$work/console.log" || { echo "FAIL: no \"$marker\" on the console" >&2; status=1; }
if grep -E -i "Call trace|BUG:|Kernel panic" "$work/console.log" >&2; then
	echo "FAIL: the kernel complained" >&2
	status=1
fi
exit $status
