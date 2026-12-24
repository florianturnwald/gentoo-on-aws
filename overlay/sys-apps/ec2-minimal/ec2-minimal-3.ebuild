# Copyright 2026 Florian Turnwald
# Distributed under the terms of the MIT No Attribution License (MIT-0)

EAPI=8

inherit systemd

DESCRIPTION="Settings for a minimal Gentoo image on EC2: network, host name, time, root size, user data"
HOMEPAGE="https://github.com/florianturnwald/gentoo-on-aws"
S="${WORKDIR}"

LICENSE="MIT-0"
SLOT="0"
KEYWORDS="amd64 arm64"
IUSE="hardened"

RDEPEND="
	app-shells/bash
	net-misc/curl
	sys-apps/systemd
"

src_install() {
	insinto /usr/lib/systemd/network
	doins "${FILESDIR}/80-ec2.network"
	local c
	for c in journald resolved timesyncd; do
		insinto "/usr/lib/systemd/${c}.conf.d"
		newins "${FILESDIR}/${c}.conf" 50-ec2.conf
	done
	# systemd-repart grows the root partition, x-systemd.growfs in fstab the file system
	insinto /usr/lib/repart.d
	doins "${FILESDIR}/50-root.conf"
	insinto /usr/lib/systemd/system-preset
	doins "${FILESDIR}/00-ec2.preset"
	if use hardened; then
		insinto /usr/lib/sysctl.d
		doins "${FILESDIR}/60-hardened.conf"
	fi
	exeinto /usr/libexec
	doexe "${FILESDIR}"/ec2-{hostname,imds,user-data}
	systemd_dounit "${FILESDIR}"/ec2-{hostname,user-data}.service
}
