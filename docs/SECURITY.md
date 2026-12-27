# Stage 1 security review

## Trust boundaries

The guest is a separate computer administered by `agent` with passwordless guest sudo. Treat guest root, terminals and guest output as untrusted. The trusted host components are macOS and its Virtualization framework, the reviewed launcher, release verification, local operator and private development storage. The prototype assumes a trustworthy Mac account. It cannot defend against a malicious process running as the same user, host compromise or a virtualization escape.

The executable is ad-hoc signed with [com.apple.security.virtualization](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.virtualization). The build verifies the signature and entitlement, then the launcher checks VZ support and validates each configuration. No privileged host daemon, personal signing identity, host sudo, system policy change, physical disk or mounted guest partition was used.

## Supply chain and provisioning

* The [official release](https://github.com/SuperagenticAI/SuperagentOS/releases/tag/v0.6.0) is unsigned. Digests establish equality to the selected release. Trust in the publisher and GitHub still matters. The release target and [ARM64 build](https://github.com/SuperagenticAI/SuperagentOS/actions/runs/52015015017/job/160825926371) agree with the local tag. The helper pins the checksum list, archive and QCOW2, permits only seven names and verifies every internal member.
* Conversion ran only on a verified private copy, using the already installed Docker Inc. signed ARM64 `qemu-img` executable. Its identifier and team were checked before use. The prototype has no QEMU runtime dependency. Never distribute that converter with the app. The host never attaches the base to VZ. It rechecks its digest before cloning.
* Private storage is `/private/tmp/SuperagentOS-Stage1-<uid>`, mode 0700. It is disposable and subject to OS cleanup. Each machine has its own disk, EFI variables, generic platform ID, configuration, lock, SSH key pair, host pin and validation record. The base is 0400. Private keys are passphrase-free, mode 0600, confined to this test directory. Production key protection and durable Application Support storage still need design review.
* Only a comment-free public Ed25519 key enters the FAT16 seed. The one-time guest marker is consumed before seed discovery. On Apple hardware the VM checks its root, disk serial, identity, unique label, USB path, read-only state, size and a digest of the entire seed bound to the boot command line. A hash here binds the selected media to host configuration. It cannot authenticate media against a hostile hypervisor. The hash is public. The host never presents the seed on resume.
* The only host key accepted on creation is an Ed25519 public key received over that VM's output-only Virtio console. The host creates the pin exclusively. A restart requires the saved pin, an exact console match and a completed proof. An unknown or changed key aborts the run. A malicious guest controls its own console. This pins the VM endpoint and does not attest guest integrity.
* Failed clones are retained. A new attempt uses an independent clone and keys. Never remove a working machine's pin, restore its enrollment marker, or reuse an enrolled disk as a template.

## Exposed devices and connections

| Channel | Policy and observations |
| --- | --- |
| Offline | No virtual NIC. Guest root saw only loopback. IPv4 attempts to 192.0.2.1 and 10.0.0.1 and IPv6 to 2001:db8::1 had no route or usable address. No IP fallback. Optional downloads require an explicitly approved path. |
| Online | One fresh NAT guest obtained a default route, resolved deb.debian.org and fetched Debian's InRelease file with HTTPS. Apple NAT can permit access to Mac and LAN services. The guest firewall permits SSH. No LAN isolation claim or ingress test. Offline machines cannot be switched by adding the flag on resume. |
| VSOCK | [VZVirtioSocketDevice](https://developer.apple.com/documentation/virtualization/vzvirtiosocketdevice) connects from the host to guest port 22. VSOCK remains a communication channel without a NIC. The app registers no guest-callable listener. No broker, filesystem server, DHCP database lookup or public TCP listener. |
| Host SSH relay | A random one-use Unix socket inside the 0700 root connects macOS OpenSSH through `nc -U` to the already selected VSOCK connection. It is unlinked after accept. The SSH subprocess uses a minimal environment, no personal config, one explicit identity, strict machine-local known hosts, batch mode, no identity agent, no Keychain, X11 or forwarding. |
| Data and peripherals | Writable guest disk, private firmware variables, first-boot read-only image-backed USB, entropy, output-only serial, VSOCK and optional NIC. No physical USB, shared folder, clipboard, graphics, camera, microphone, host agent, browser, login secrets or personal files passed to the guest. No virtiofs mount observed. |

The launcher emits selected event names and checked metrics. Raw guest streams, keys and credentials are excluded from diagnostic logs. The probe executes fixed commands only. There is no terminal emulator or automated access to host services.

## Limits before distribution

The modified EFI and root filesystem are test artifacts. Secure Boot and signed image updates remain untested. The local socket and unencrypted test keys rely on host account isolation. A disk can grow to 40 GiB and multiple sparse images can exhaust storage. No stress test covered low disk space, suspend, termination during provisioning, malicious console floods or recovery from filesystem corruption. Only this Mac and SDK combination ran. Retest other Apple Silicon and macOS versions, systemd SSH activation and USB behavior before shipping.
