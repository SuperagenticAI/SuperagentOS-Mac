# SuperagentOS ARM64 handover for the OS team

**Decision for review, 27 December 2026.** Preserve v0.6.0. The Mac proof needs two guest changes and a release packaging change. Keep the existing SSH service and systemd VSOCK implementation. No new release or Actions run is requested.

## What the Mac measured

The baseline is tag `v0.6.0`, commit `9164faddeae1da4b20d9055f873d030cc5bb17d7`. All trials used the released kernel and initial RAM disk. The host started the EFI application in the disk's EFI system partition. It never used direct kernel boot.

| Fresh disk trial | Observation | Implication |
| --- | --- | --- |
| Stock content, larger virtual capacity | ext4 mounted and grew, first-boot marker disappeared, no operator key was installed. 638 console bytes and no usable host pin in 24.65 s. | Stock does boot. Authentication cannot proceed safely. |
| Only GRUB console changed | `console=tty0 console=hvc0` exposed Linux init, SuperagentOS, root growth, one seed and an explicit non-removable rejection. | The Apple serial port needs the Virtio console. Retain `ttyAMA0` on ordinary ARM64 QCOW2. |
| Apple enrollment check with incorrect digest | Measured Apple VM, whole USB disk, RM 0, RO 1, 8,388,608 bytes. Digest rejected. Marker consumed, no key installed. | RO alone cannot authorize enrollment. |
| Correct digest on a new clone | Operator enrolled once. SSH worked via VSOCK 22 with an Ed25519 key pinned from `/dev/console`. Two seedless restarts retained the same identity and project. | Existing root, serial, network-independent management and resize logic suffice on this build. |

The detailed timings are in [BENCHMARKS.md](BENCHMARKS.md). The final Apple enrollment branch below is the one booted on the positive and negative offline clones. Earlier trials, including the single NAT test, used that branch's checks without the Linux fallback. No NAT run was repeated.

## Scope of the change

* `build/disk.sh` embeds GRUB configuration into `EFI/BOOT/BOOTAA64.EFI`. Editing a conventional Linux GRUB defaults file would leave this boot path unchanged. An opt-in secondary EFI application allows a separate ARM64 RAW artifact after ordinary QCOW2 creation. Gzip supports native Mac decompression. Preserve the existing ISO, installer and Linux launcher paths.
* `rootfs/usr/local/lib/superagentos/enroll` keeps its existing early marker consumption, VM check, `/dev/vda2`, `SAOS-INSTANCE`, `growpart`, `resize2fs`, key validation and trusted console output. The Apple branch also requires a host-pinned full seed hash, a fresh template, detected Apple VM and the measured read-only USB characteristics. Existing `seed.sh` still requires one unambiguous label. There is no retry or fallback on a bad pin. Absent the Apple flag, the original removable-media gate applies.
* The OS team's `tools/vm.py` uses QEMU's serial buffer and TCP forwarding. The Mac reads its own VZ console and connects **outbound** through VSOCK. The shipped Debian systemd 257.13 generator supplied `sshd-vsock.socket` on the tested image. The [Debian generator manual](https://manpages.debian.org/trixie/systemd/systemd-ssh-generator.8.en.html) describes this behavior. The guest clients in `request.py` and `mcpfs.py` serve a different purpose. Do not enable the credential broker, add a proxy, or open a host port for this path.

## Candidate patch against the frozen tag

This diff applies to two files exported from the tag and passes `bash -n` on both. Its enrollment logic was compared against the actual successful clone after stripping comments and padding. The Linux packaging commands have **not** run. The [GRUB utility reference](https://manpages.debian.org/trixie/grub-common/grub-mkstandalone.1.en.html) documents the compression option. Review the boot personalization contract below before integrating.

```diff
--- a/build/disk.sh
+++ b/build/disk.sh
@@ -34,4 +34,13 @@
     --output=/tmp/disk.efi "boot/grub/grub.cfg=/tmp/disk.cfg"
 mv "$root/tmp/disk.efi" "$vm/$filename"
+if [[ $arch == arm64 && ${SAOS_APPLE_RAW:-0} == 1 ]]; then
+    pin=$(printf '%064d' 0)
+    sed -i "s/console=ttyAMA0,115200n8$/console=hvc0 saos.seed_sha256=$pin/" "$root/tmp/disk.cfg"
+    grep -Fq "console=hvc0 saos.seed_sha256=$pin" "$root/tmp/disk.cfg"
+    chroot "$root" grub-mkstandalone --format="$efi" --locales="" --fonts="" --compress=no \
+        --modules="part_gpt ext2 search search_fs_uuid linux normal" \
+        --output=/tmp/apple.efi "boot/grub/grub.cfg=/tmp/disk.cfg"
+    mv "$root/tmp/apple.efi" "$vm/apple.efi"
+fi
 rm "$root/tmp/disk.cfg"
 # All identities are generated independently in writable instance overlays.
@@ -65,2 +74,8 @@
 mv "$vm/$name.qcow2" "out/$name.qcow2"
 (cd out && sha256sum "$name.iso" "$name.packages.tsv" "$name.qcow2" > "$name.sha256")
+if [[ -f $vm/apple.efi ]]; then
+    mcopy -o -i "$vm/esp.img" "$vm/apple.efi" "::/EFI/BOOT/$filename"
+    dd if="$vm/esp.img" of="$vm/disk.raw" bs=1M seek=1 conv=notrunc status=none
+    gzip -n -1 -c "$vm/disk.raw" > "out/$name-apple.raw.gz"
+    (cd out && sha256sum "$name-apple.raw.gz" > "$name-apple.sha256")
+fi
--- a/rootfs/usr/local/lib/superagentos/enroll
+++ b/rootfs/usr/local/lib/superagentos/enroll
@@ -8,5 +8,7 @@
 marker=/etc/superagentos/first-boot
 host=/etc/ssh/ssh_host_ed25519_key
+template=0
 if [[ -e $marker ]]; then
+    template=1
     # Consume before reading any seed. Missing/invalid media burns this
     # overlay's enrollment opportunity. Never reopen on loss of a key.
@@ -41,7 +43,18 @@
     seed=$(find_seed)
     echo 'Found one SAOS_SEED. Checking removable media.'
-    [[ -b $seed && $(lsblk -dnro RM "$seed") == 1 ]] || {
-        echo 'Refusing a non-removable seed.' >&2; exit 1
-    }
+    if [[ " $(</proc/cmdline) " == *" saos.seed_sha256="* ]]; then
+        [[ $template == 1 && $(systemd-detect-virt --vm) == apple ]]
+        mapfile -t pins < <(tr ' ' '\n' </proc/cmdline | sed -n 's/^saos\.seed_sha256=//p')
+        [[ ${#pins[@]} == 1 && ${pins[0]} =~ ^[0-9a-f]{64}$ ]]
+        [[ -b $seed && $seed == /dev/sda ]]
+        media=$(lsblk -bdnro RM,RO,TRAN,SIZE "$seed")
+        echo "SAOS_MEDIA apple $media"
+        [[ $media == "0 1 usb 8388608" ]]
+        [[ $(sha256sum "$seed") == "${pins[0]}  $seed" ]] || { echo 'Seed digest rejected'; exit 1; }
+    else
+        [[ -b $seed && $(lsblk -dnro RM "$seed") == 1 ]] || {
+            echo 'Refusing a non-removable seed.' >&2; exit 1
+        }
+    fi
     dir=$(mktemp -d /run/enroll.XXXXXXXX)
     cleanup() {
```

## Host contract and follow-up validation

1. Use `SAOS_APPLE_RAW=1` only for an approved ARM64 builder trial. Pin both the compressed artifact and the decompressed base by digest in trusted release metadata. Check that the new template contains no preexisting machine identity or keys. The zero placeholder must cause enrollment failure if it remains unchanged.
2. Define a stable, versioned personalization location. In this candidate the host must locate the sole `saos.seed_sha256=` followed by 64 zeros **inside the verified standalone EFI file**, then replace only those digits on a private clone before first boot. Bind them to the SHA-256 of a fresh, immutable 8 MiB FAT16 seed containing one public key. Reject zero, missing or duplicate placeholders and refuse unknown templates. Test this against the real new artifact before adoption. An explicit GRUB configuration file in the ESP would be preferable if EFI binaries will be signed. Modifying a signed executable would invalidate its signature.
3. Stage 1 used pinned offsets only on the frozen, hash-checked RAW. [Storage.swift](../Sources/Storage.swift) edits the 24-byte console setting at byte 5,627,346. [Experiment.swift](../Sources/Experiment.swift) reclaims GRUB comments for the argument and updates the 3,771-byte enrollment script at byte 741,355,520 without moving data. These offsets are specific to this one image. Retire both edits when the official artifact exists.
4. Test negative cases on a fresh clone each time. Include missing and duplicate labels, malformed and duplicate pins, wrong media size or transport, writable media, wrong root serial, unpersonalized images and a second seed on an enrolled guest. Verify the existing Linux VM and live installer paths, especially `tests/seed-discovery.sh`, `tests/template.py`, `tests/vm.sh` and `tests/boot.sh`. Those Linux regression suites were outside this Mac run.
5. Recheck the generator after systemd or kernel changes. Verify that the per-connection SSH unit enforces the same authentication policy as regular SSH. Treat a missing VSOCK service or trusted pin as a failed boot for management purposes. Never silently enable NAT.

No core checkout, release asset, CI workflow or tag was modified.
