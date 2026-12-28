# Copyright 2026 Florian Turnwald
# Distributed under the terms of the MIT No Attribution License (MIT-0)

EAPI=8

inherit systemd unpacker verify-sig

DESCRIPTION="AWS Systems Manager agent for Run Command and Session Manager (binary package)"
HOMEPAGE="https://github.com/aws/amazon-ssm-agent"
# dual-stack endpoint: the build servers reach the internet only over IPv6
AWS_URI="https://s3.dualstack.us-east-1.amazonaws.com/amazon-ssm-us-east-1/${PV}"
SRC_URI="
	amd64? (
		${AWS_URI}/debian_amd64/amazon-ssm-agent.deb -> ${P}-amd64.deb
		verify-sig? ( ${AWS_URI}/debian_amd64/amazon-ssm-agent.deb.sig -> ${P}-amd64.deb.sig )
	)
	arm64? (
		${AWS_URI}/debian_arm64/amazon-ssm-agent.deb -> ${P}-arm64.deb
		verify-sig? ( ${AWS_URI}/debian_arm64/amazon-ssm-agent.deb.sig -> ${P}-arm64.deb.sig )
	)
"
S="${WORKDIR}"

# Apache-2.0 is the agent itself, the others are the statically linked Go modules
LICENSE="Apache-2.0 BSD BSD-2 ISC MIT MPL-2.0"
SLOT="0"
KEYWORDS="-* amd64 arm64"
IUSE="+verify-sig"
RESTRICT="mirror strip"

RDEPEND="
	!app-admin/amazon-ssm-agent
	app-admin/sudo
	app-misc/ca-certificates
	sys-apps/shadow
	sys-apps/systemd
"

QA_PREBUILT="usr/bin/*"

src_unpack() {
	local deb=${P}-${ARCH}.deb
	# the key from the AWS documentation, valid until 2027-11-25
	use verify-sig && verify-sig_verify_detached "${DISTDIR}/${deb}"{,.sig} "${FILESDIR}/amazon-ssm-agent.asc"
	unpack_deb "${deb}"
}

src_install() {
	# without the updater and ssm-cli: updates come from Portage
	dobin usr/bin/{amazon-ssm-agent,ssm-agent-worker,ssm-document-worker,ssm-session-worker,ssm-session-logger}
	insinto /etc/amazon/ssm
	doins etc/amazon/ssm/{amazon-ssm-agent.json,seelog.xml}.template
	systemd_dounit lib/systemd/system/amazon-ssm-agent.service
	systemd_install_dropin amazon-ssm-agent.service "${FILESDIR}/upheld.conf"
	keepdir /var/lib/amazon/ssm
	dodoc etc/amazon/ssm/{README,RELEASENOTES,NOTICE}.md
}

pkg_postinst() {
	# as in app-admin/amazon-ssm-agent: an agent that is enabled already gets the link for UpheldBy= too
	if systemctl --root="${ROOT:-/}" --quiet is-enabled amazon-ssm-agent.service 2>/dev/null; then
		systemctl --root="${ROOT:-/}" enable amazon-ssm-agent.service
	fi
}
