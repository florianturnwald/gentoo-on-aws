# Copyright 2026 Florian Turnwald
# Distributed under the terms of the MIT No Attribution License (MIT-0)

EAPI=8

inherit go-module systemd

DESCRIPTION="Amazon CloudWatch agent for metrics and logs"
HOMEPAGE="https://github.com/aws/amazon-cloudwatch-agent"
# The archive with the Go modules is created by sources.sh, see README.md
SRC_URI="
	fetch+https://github.com/aws/${PN}/archive/refs/tags/v${PV}.tar.gz -> ${P}.tar.gz
	${P}-vendor.tar.xz
"

# MIT is the agent itself, the others are the statically linked Go modules
LICENSE="MIT Apache-2.0 BSD BSD-2 CC0-1.0 ISC MPL-2.0"
SLOT="0"
KEYWORDS="amd64 arm64"
# fetch: the archive with the modules has no public address
# strip: done by the linker, so the build server needs no binutils for the target architecture
# test: the tests need AWS access
RESTRICT="fetch strip test"

RDEPEND="
	!app-admin/amazon-cloudwatch-agent-bin
	acct-group/cwagent
	acct-user/cwagent
	app-misc/ca-certificates
	sys-apps/systemd
	sys-process/procps
"
BDEPEND=">=dev-lang/go-1.26.9:="

AGENT=/opt/aws/amazon-cloudwatch-agent
QA_PREBUILT="${AGENT#/}/bin/*"

pkg_nofetch() {
	einfo "Create the distfiles and upload them to the package bucket:"
	einfo "  bash sources.sh create && bash sources.sh upload"
}

src_compile() {
	local -x CGO_ENABLED=0
	local cmd
	for cmd in amazon-cloudwatch-agent amazon-cloudwatch-agent-config-wizard config-downloader \
		config-translator start-amazon-cloudwatch-agent workload-discovery; do
		ego build -trimpath -ldflags "-s -w" -o "bin/${cmd}" "./cmd/${cmd}"
	done
	echo "${PV}" > bin/CWAGENT_VERSION || die
}

src_install() {
	# the paths are fixed in the agent and in amazon-cloudwatch-agent-ctl
	exeinto "${AGENT}/bin"
	doexe bin/{amazon-cloudwatch-agent,amazon-cloudwatch-agent-config-wizard,config-downloader}
	doexe bin/{config-translator,start-amazon-cloudwatch-agent,workload-discovery}
	doexe packaging/dependencies/amazon-cloudwatch-agent-ctl
	fperms 0700 "${AGENT}/bin/workload-discovery"
	insinto "${AGENT}/bin"
	doins bin/CWAGENT_VERSION
	insinto "${AGENT}/etc"
	doins cfg/commonconfig/common-config.toml
	insinto "${AGENT}/doc"
	newins translator/config/schema.json amazon-cloudwatch-agent-schema.json
	doins "${FILESDIR}/example-ipv6.json"
	insinto "${AGENT}"
	doins licensing/{LICENSE,NOTICE,THIRD-PARTY-LICENSES}

	keepdir "${AGENT}"/{logs,priv,var}
	dosym -r "${AGENT}/bin/amazon-cloudwatch-agent-ctl" /usr/bin/amazon-cloudwatch-agent-ctl
	dosym -r "${AGENT}/etc" /etc/amazon/amazon-cloudwatch-agent
	dosym -r "${AGENT}/logs" /var/log/amazon/amazon-cloudwatch-agent
	systemd_dounit packaging/dependencies/amazon-cloudwatch-agent.service

	newenvd - 50amazon-cloudwatch-agent <<<"CONFIG_PROTECT=\"${AGENT}/etc\""
	dodoc README.md RELEASE_NOTES
}

pkg_postinst() {
	# not with keepdir: the agent reads every file in this directory as its configuration
	mkdir -p "${EROOT}${AGENT}/etc/amazon-cloudwatch-agent.d" || die

	elog "Example for instances that have only IPv6 to the internet:"
	elog "  amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -s \\"
	elog "    -c file:${AGENT}/doc/example-ipv6.json"
	elog "The JMX metrics are not included, they need a prebuilt Java archive."
}
