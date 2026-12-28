# Copyright 2026 Florian Turnwald
# Distributed under the terms of the MIT No Attribution License (MIT-0)

EAPI=8

inherit systemd unpacker verify-sig

# the path of a version contains the build number of AWS
MY_PV=${PV}b2314
DESCRIPTION="Amazon CloudWatch agent for metrics and logs (binary package)"
HOMEPAGE="https://github.com/aws/amazon-cloudwatch-agent"
# dual-stack endpoint: the build servers reach the internet only over IPv6
AWS_URI="https://s3.dualstack.us-east-1.amazonaws.com/amazoncloudwatch-agent-us-east-1/debian"
SRC_URI="
	amd64? (
		${AWS_URI}/amd64/${MY_PV}/amazon-cloudwatch-agent.deb -> ${P}-amd64.deb
		verify-sig? ( ${AWS_URI}/amd64/${MY_PV}/amazon-cloudwatch-agent.deb.sig -> ${P}-amd64.deb.sig )
	)
	arm64? (
		${AWS_URI}/arm64/${MY_PV}/amazon-cloudwatch-agent.deb -> ${P}-arm64.deb
		verify-sig? ( ${AWS_URI}/arm64/${MY_PV}/amazon-cloudwatch-agent.deb.sig -> ${P}-arm64.deb.sig )
	)
"
S="${WORKDIR}"

# MIT is the agent itself, the others are the statically linked Go modules and the Java archive for JMX
LICENSE="MIT Apache-2.0 BSD BSD-2 CC0-1.0 ISC MPL-2.0"
SLOT="0"
KEYWORDS="-* amd64 arm64"
IUSE="+verify-sig"
RESTRICT="mirror strip"

RDEPEND="
	!app-admin/amazon-cloudwatch-agent
	acct-group/cwagent
	acct-user/cwagent
	app-misc/ca-certificates
	sys-apps/systemd
	sys-process/procps
"

AGENT=/opt/aws/amazon-cloudwatch-agent
QA_PREBUILT="${AGENT#/}/bin/*"

src_unpack() {
	local deb=${P}-${ARCH}.deb
	# the key from the AWS documentation
	use verify-sig && verify-sig_verify_detached "${DISTDIR}/${deb}"{,.sig} "${FILESDIR}/amazon-cloudwatch-agent.asc"
	unpack_deb "${deb}"
}

src_install() {
	local dir=${AGENT#/}
	exeinto "${AGENT}/bin"
	doexe "${dir}"/bin/{amazon-cloudwatch-agent,amazon-cloudwatch-agent-config-wizard,amazon-cloudwatch-agent-ctl}
	doexe "${dir}"/bin/{config-downloader,config-translator,start-amazon-cloudwatch-agent,workload-discovery}
	fperms 0700 "${AGENT}/bin/workload-discovery"
	insinto "${AGENT}/bin"
	doins "${dir}"/bin/{CWAGENT_VERSION,opentelemetry-jmx-metrics.jar}
	insinto "${AGENT}/etc"
	doins "${dir}/etc/common-config.toml"
	insinto "${AGENT}/doc"
	doins "${dir}/doc/amazon-cloudwatch-agent-schema.json" "${FILESDIR}/example-ipv6.json"
	insinto "${AGENT}"
	doins "${dir}"/{LICENSE,NOTICE,THIRD-PARTY-LICENSES}

	keepdir "${AGENT}"/{logs,priv,var}
	dosym -r "${AGENT}/bin/amazon-cloudwatch-agent-ctl" /usr/bin/amazon-cloudwatch-agent-ctl
	dosym -r "${AGENT}/etc" /etc/amazon/amazon-cloudwatch-agent
	dosym -r "${AGENT}/logs" /var/log/amazon/amazon-cloudwatch-agent
	systemd_dounit etc/systemd/system/amazon-cloudwatch-agent.service

	newenvd - 50amazon-cloudwatch-agent <<<"CONFIG_PROTECT=\"${AGENT}/etc\""
	dodoc "${dir}/RELEASE_NOTES"
}

pkg_postinst() {
	# not with keepdir: the agent reads every file in this directory as its configuration
	mkdir -p "${EROOT}${AGENT}/etc/amazon-cloudwatch-agent.d" || die

	elog "Example for instances that have only IPv6 to the internet:"
	elog "  amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -s \\"
	elog "    -c file:${AGENT}/doc/example-ipv6.json"
}
