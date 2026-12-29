# Copyright 2026 Florian Turnwald
# Distributed under the terms of the MIT No Attribution License (MIT-0)

EAPI=8

CRATES="
	adler2@2.0.1
	ahash@0.8.12
	aho-corasick@1.1.5
	android_system_properties@0.1.6
	anstream@1.0.0
	anstyle-parse@1.0.0
	anstyle-query@1.1.5
	anstyle-wincon@3.0.11
	anstyle@1.0.14
	arc-swap@1.9.2
	arraydeque@0.5.1
	async-trait@0.1.92
	atomic-waker@1.1.2
	autocfg@1.5.1
	aws-config@1.12.0
	aws-credential-types@1.3.0
	aws-lc-rs@1.18.1
	aws-lc-sys@0.45.0
	aws-nitro-enclaves-cose@0.6.1
	aws-nitro-enclaves-image-format@0.8.1
	aws-runtime@1.10.0
	aws-sdk-kms@1.123.0
	aws-sdk-sso@1.114.0
	aws-sdk-ssooidc@1.116.0
	aws-sdk-sts@1.119.0
	aws-sigv4@1.6.0
	aws-smithy-async@1.3.0
	aws-smithy-http-client@1.5.0
	aws-smithy-http@0.64.1
	aws-smithy-json@0.63.1
	aws-smithy-observability@0.3.0
	aws-smithy-query@0.62.1
	aws-smithy-runtime-api-macros@1.1.0
	aws-smithy-runtime-api@1.19.0
	aws-smithy-runtime@1.16.0
	aws-smithy-schema@0.2.1
	aws-smithy-types@1.8.1
	aws-smithy-xml@0.62.1
	aws-types@1.6.0
	base64-simd@0.8.0
	base64@0.22.1
	base64@0.23.1
	bitflags@1.3.2
	bitflags@2.13.2
	block-buffer@0.10.4
	block-buffer@0.12.1
	bollard-stubs@1.53.1-rc.29.3.1
	bollard@0.21.1
	bs58@0.5.1
	bumpalo@3.20.3
	byteorder@1.5.0
	bytes-utils@0.1.4
	bytes@1.12.1
	cc@1.6.0
	cfg-if@1.0.5
	cfg_aliases@0.2.2
	chacha20@0.10.2
	chrono@0.4.45
	ciborium-io@0.2.2
	ciborium-ll@0.2.2
	ciborium@0.2.2
	clap@4.5.61
	clap_builder@4.5.61
	clap_lex@1.1.1
	cmake@0.1.58
	cmov@0.5.4
	colorchoice@1.0.5
	combine@4.6.8
	const-oid@0.10.2
	core-foundation-sys@0.8.7
	core-foundation@0.10.1
	core-foundation@0.9.4
	core_detect@1.0.0
	cpufeatures@0.2.17
	cpufeatures@0.3.1
	crc-catalog@2.5.0
	crc32fast@1.5.2
	crc@3.4.0
	critical-section@1.2.0
	crossbeam-channel@0.5.17
	crossbeam-epoch@0.9.21
	crossbeam-utils@0.8.23
	crunchy@0.2.4
	crypto-common@0.1.7
	crypto-common@0.2.2
	ctor-proc-macro@0.0.6
	ctor@0.4.3
	ctutils@0.4.8
	darling@0.24.1
	darling_core@0.24.1
	darling_macro@0.24.1
	data-encoding@2.11.1
	defmt-macros@1.1.1
	defmt-parser@1.0.0
	defmt@1.1.1
	deranged@0.5.8
	digest@0.10.7
	digest@0.11.3
	displaydoc@0.2.7
	dtor-proc-macro@0.0.5
	dtor@0.0.6
	dunce@1.0.5
	dyn-clone@1.0.20
	either@1.19.0
	encoding_rs@0.8.42
	env_logger@0.10.2
	equivalent@1.0.2
	errno@0.3.14
	fastrand@2.5.0
	filetime@0.2.29
	find-msvc-tools@0.1.14
	flate2@1.1.10
	flexi_logger@0.25.6
	fnv@1.0.7
	foreign-types-shared@0.1.1
	foreign-types@0.3.2
	form_urlencoded@1.2.3
	fs_extra@1.3.0
	futures-channel@0.3.34
	futures-core@0.3.34
	futures-executor@0.3.34
	futures-io@0.3.34
	futures-macro@0.3.34
	futures-sink@0.3.34
	futures-task@0.3.34
	futures-util@0.3.34
	futures@0.3.34
	generic-array@0.14.7
	getrandom@0.2.17
	getrandom@0.4.3
	glob@0.3.4
	h2@0.4.20
	half@2.7.1
	hashbrown@0.12.3
	hashbrown@0.14.5
	hashbrown@0.17.1
	hashlink@0.9.1
	hermit-abi@0.5.3
	hex@0.4.3
	hickory-net@0.26.3
	hickory-proto@0.26.3
	hickory-resolver@0.26.3
	hmac@0.13.0
	home@0.5.12
	http-body-util@0.1.5
	http-body@1.1.0
	http@1.5.0
	httparse@1.10.1
	httpdate@1.0.3
	humantime@2.4.0
	hybrid-array@0.4.15
	hyper-named-pipe@0.1.1
	hyper-rustls@0.27.10
	hyper-util@0.1.21
	hyper@1.12.0
	hyperlocal@0.9.1
	iana-time-zone-haiku@0.1.2
	iana-time-zone@0.1.65
	icu_collections@2.1.1
	icu_locale_core@2.1.1
	icu_normalizer@2.1.1
	icu_normalizer_data@2.1.1
	icu_properties@2.1.2
	icu_properties_data@2.1.2
	icu_provider@2.1.1
	ident_case@1.0.1
	idna@1.1.0
	idna_adapter@1.2.1
	indexmap@1.9.3
	indexmap@2.14.2
	inotify-sys@0.1.8
	inotify@0.10.2
	ipconfig@0.3.4
	ipnet@2.12.2
	is-terminal@0.4.17
	is_terminal_polyfill@1.70.2
	itoa@1.0.18
	jiff-core@0.1.1
	jiff-static@0.2.38
	jiff-tzdb-platform@0.1.3
	jiff-tzdb@0.1.9
	jiff@0.2.38
	jni-macros@0.22.4
	jni-sys-macros@0.4.1
	jni-sys@0.4.1
	jni@0.22.4
	jobserver@0.1.35
	js-sys@0.3.106
	lazy_static@1.5.1
	libc@0.2.190
	linux-raw-sys@0.12.1
	litemap@0.7.4
	litemap@0.8.3
	lock_api@0.4.14
	log@0.4.34
	memchr@2.8.3
	memoffset@0.7.1
	memoffset@0.9.1
	miniz_oxide@0.9.1
	mio@1.2.4
	moka@0.12.16
	multiversion_no_op@1.0.0
	ndk-context@0.1.1
	nix@0.26.4
	nix@0.31.3
	nu-ansi-term@0.49.0
	num-bigint@0.2.6
	num-complex@0.2.4
	num-conv@0.2.2
	num-derive@0.4.2
	num-integer@0.1.47
	num-iter@0.1.46
	num-rational@0.2.4
	num-traits@0.2.19
	num@0.2.1
	num_cpus@1.17.0
	once_cell@1.21.4
	once_cell_polyfill@1.70.2
	openssl-macros@0.1.1
	openssl-probe@0.2.1
	openssl-sys@0.9.117
	openssl@0.10.81
	outref@0.5.2
	page_size@0.6.0
	parking_lot@0.12.5
	parking_lot_core@0.9.12
	percent-encoding@2.3.2
	pin-project-lite@0.2.19
	pin-utils@0.1.1
	pkg-config@0.3.34
	portable-atomic-util@0.2.8
	portable-atomic@1.15.0
	potential_utf@0.1.4
	powerfmt@0.2.1
	ppv-lite86@0.2.21
	prefix-trie@0.8.4
	proc-macro2@1.0.107
	quote@1.0.47
	r-efi@6.0.0
	rand@0.10.3
	rand@0.8.8
	rand_chacha@0.3.1
	rand_core@0.10.1
	rand_core@0.6.4
	redox_syscall@0.5.18
	ref-cast-impl@1.0.27
	ref-cast@1.0.27
	regex-automata@0.4.18
	regex-lite@0.1.9
	regex-syntax@0.8.11
	regex@1.13.1
	resolv-conf@0.7.6
	ring@0.17.14
	rustc_version@0.4.1
	rustix@1.1.6
	rustls-native-certs@0.8.4
	rustls-pki-types@1.15.1
	rustls-webpki@0.103.16
	rustls@0.23.46
	rustversion@1.0.23
	ryu@1.0.23
	same-file@1.0.6
	schannel@0.1.29
	schemars@0.9.0
	schemars@1.2.2
	scopeguard@1.2.0
	security-framework-sys@2.17.0
	security-framework@3.7.0
	semver@1.0.28
	serde@1.0.230
	serde_bytes@0.11.19
	serde_core@1.0.230
	serde_derive@1.0.230
	serde_json@1.0.157
	serde_repr@0.1.21
	serde_urlencoded@0.7.1
	serde_with@3.24.0
	serde_with_macros@3.24.0
	sha1@0.10.7
	sha2@0.10.9
	sha2@0.11.0
	shlex@2.0.1
	signal-hook-registry@1.4.8
	signal-hook@0.3.18
	simd-adler32@0.3.10
	simd_cesu8@1.2.0
	simdutf8@0.1.5
	slab@0.4.12
	smallvec@1.16.2
	socket2@0.6.5
	stable_deref_trait@1.2.1
	strsim@0.11.1
	subtle@2.6.1
	syn@2.0.119
	syn@3.0.6
	synstructure@0.14.0
	system-configuration-sys@0.6.0
	system-configuration@0.7.0
	tagptr@0.2.0
	tar@0.4.46
	tempfile@3.27.0
	termcolor@1.4.1
	thiserror-impl@1.0.69
	thiserror-impl@2.0.21
	thiserror@1.0.69
	thiserror@2.0.21
	threadpool@1.8.1
	time-core@0.1.9
	time-macros@0.2.32
	time@0.3.55
	tinystr@0.8.2
	tinyvec@1.13.3
	tokio-macros@2.7.2
	tokio-rustls@0.26.6
	tokio-util@0.7.19
	tokio@1.53.3
	tower-layer@0.3.3
	tower-service@0.3.3
	tower@0.5.3
	tracing-attributes@0.1.31
	tracing-core@0.1.36
	tracing@0.1.44
	try-lock@0.2.5
	typenum@1.20.1
	unicode-ident@1.0.26
	untrusted@0.9.0
	url@2.5.9
	urlencoding@2.1.3
	utf8_iter@1.0.4
	utf8parse@0.2.2
	uuid@1.27.0
	vcpkg@0.2.15
	version_check@0.9.5
	vmm-sys-util@0.15.0
	vsimd@0.8.0
	vsock@0.5.4
	walkdir@2.5.0
	want@0.3.2
	wasi@0.11.1+wasi-snapshot-preview1
	wasm-bindgen-macro-support@0.2.129
	wasm-bindgen-macro@0.2.129
	wasm-bindgen-shared@0.2.129
	wasm-bindgen@0.2.129
	widestring@1.2.1
	winapi-i686-pc-windows-gnu@0.4.0
	winapi-util@0.1.11
	winapi-x86_64-pc-windows-gnu@0.4.0
	winapi@0.3.9
	windows-core@0.62.2
	windows-implement@0.60.2
	windows-interface@0.59.3
	windows-link@0.2.1
	windows-registry@0.6.1
	windows-result@0.4.1
	windows-strings@0.5.1
	windows-sys@0.48.0
	windows-sys@0.52.0
	windows-sys@0.61.2
	windows-targets@0.48.5
	windows-targets@0.52.6
	windows_aarch64_gnullvm@0.48.5
	windows_aarch64_gnullvm@0.52.6
	windows_aarch64_msvc@0.48.5
	windows_aarch64_msvc@0.52.6
	windows_i686_gnu@0.48.5
	windows_i686_gnu@0.52.6
	windows_i686_gnullvm@0.52.6
	windows_i686_msvc@0.48.5
	windows_i686_msvc@0.52.6
	windows_x86_64_gnu@0.48.5
	windows_x86_64_gnu@0.52.6
	windows_x86_64_gnullvm@0.48.5
	windows_x86_64_gnullvm@0.52.6
	windows_x86_64_msvc@0.48.5
	windows_x86_64_msvc@0.52.6
	writeable@0.6.4
	xattr@1.6.1
	xmlparser@0.13.6
	yaml-rust2@0.9.0
	yoke-derive@0.8.4
	yoke@0.8.1
	zerocopy-derive@0.8.61
	zerocopy@0.8.61
	zerofrom-derive@0.1.8
	zerofrom@0.1.5
	zeroize@1.9.1
	zerotrie@0.2.3
	zerovec-derive@0.11.6
	zerovec@0.11.5
	zlib-rs@0.6.8
	zmij@1.0.23
"
RUST_MIN_VER="1.94.1"

inherit cargo flag-o-matic linux-info systemd tmpfiles udev

DESCRIPTION="Command line tool, resource allocator and vsock proxy for AWS Nitro Enclaves"
HOMEPAGE="https://github.com/aws/aws-nitro-enclaves-cli"
SRC_URI="
	https://github.com/aws/${PN}/archive/refs/tags/v${PV}.tar.gz -> ${P}.tar.gz
	${CARGO_CRATE_URIS}
"

# GPL-2 is the kernel and nsm.ko for the enclave, they come as binaries from upstream
LICENSE="Apache-2.0 GPL-2"
# Dependent crate licenses
LICENSE+=" BSD ISC MIT Unicode-3.0 ZLIB"
SLOT="0"
KEYWORDS="amd64 arm64"
# The tests need an instance with enclaves
RESTRICT="mirror test"

# file: used by nitro-enclaves-allocator
DEPEND="dev-libs/openssl:="
RDEPEND="
	${DEPEND}
	acct-group/ne
	sys-apps/file
	sys-apps/systemd
"
BDEPEND="virtual/pkgconfig"

CONFIG_CHECK="~NITRO_ENCLAVES ~VIRTIO_VSOCKETS ~HUGETLBFS"
QA_PREBUILT="usr/share/nitro_enclaves/blobs/*"

pkg_setup() {
	linux-info_pkg_setup
	rust_pkg_setup
}

src_configure() {
	# aws-lc-sys has to compile the CPU jitter entropy source with -O0 and
	# loses this when CFLAGS set another level. Its own files get -O3 anyway
	filter-flags '-O*'
	cargo_src_configure
}

src_compile() {
	cargo_src_compile --bins -p ${PN} -p vsock-proxy
}

src_install() {
	local arch=x86_64
	use arm64 && arch=aarch64

	dobin "$(cargo_target_dir)"/{nitro-cli,vsock-proxy} bootstrap/nitro-enclaves-allocator
	insinto /etc/nitro_enclaves
	doins bootstrap/allocator.yaml vsock_proxy/configs/vsock-proxy.yaml
	systemd_dounit bootstrap/nitro-enclaves-allocator.service

	# Kernel, init and nsm.ko for the enclave. linuxkit is only for build-enclave, which needs Docker
	insinto /usr/share/nitro_enclaves/blobs
	doins blobs/${arch}/{*Image,cmdline,nsm.ko}
	exeinto /usr/share/nitro_enclaves/blobs
	doexe blobs/${arch}/{init,linuxkit}

	# The RPM of Amazon Linux creates these files in its scripts
	newtmpfiles - nitro_enclaves.conf <<-EOF
		d /run/nitro_enclaves 0775 root ne
		d /var/log/nitro_enclaves 1775 root ne
		f /var/log/nitro_enclaves/nitro_enclaves.log 0664 root ne
	EOF
	udev_newrules - 99-nitro_enclaves.rules <<-EOF
		KERNEL=="nitro_enclaves", SUBSYSTEM=="misc", OWNER="root", GROUP="ne", MODE="0660", TAG+="systemd"
	EOF
	dodoc README.md
}

pkg_postinst() {
	tmpfiles_process nitro_enclaves.conf
	udev_reload
	elog "Members of the group ne can use enclaves. Reserve CPUs and memory in"
	elog "/etc/nitro_enclaves/allocator.yaml, then start nitro-enclaves-allocator."
}

pkg_postrm() {
	udev_reload
}
