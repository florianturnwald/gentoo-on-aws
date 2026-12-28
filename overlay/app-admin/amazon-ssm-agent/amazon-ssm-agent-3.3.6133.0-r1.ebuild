# Copyright 2026 Florian Turnwald
# Distributed under the terms of the MIT No Attribution License (MIT-0)

EAPI=8

inherit go-module systemd

DESCRIPTION="AWS Systems Manager agent for Run Command and Session Manager"
HOMEPAGE="https://github.com/aws/amazon-ssm-agent"
# The Go modules are part of the source archive
SRC_URI="https://github.com/aws/${PN}/archive/refs/tags/${PV}.tar.gz -> ${P}.tar.gz"

# Apache-2.0 is the agent itself, the others are the statically linked Go modules
LICENSE="Apache-2.0 BSD BSD-2 ISC MIT MPL-2.0"
SLOT="0"
KEYWORDS="amd64 arm64"
# strip: done by the linker, test: the tests need AWS access
RESTRICT="mirror strip test"

RDEPEND="
	!app-admin/amazon-ssm-agent-bin
	app-admin/sudo
	app-misc/ca-certificates
	sys-apps/shadow
	sys-apps/systemd
"
BDEPEND=">=dev-lang/go-1.26:="

QA_PREBUILT="usr/bin/*"

src_prepare() {
	default
	# upstream writes the version into the source during its release build
	echo "${PV}" > VERSION || die
	sed -i "s/^const Version = .*/const Version = \"${PV}\"/" agent/version/version.go || die
}

src_compile() {
	local -x CGO_ENABLED=0
	local out=(-trimpath -ldflags "-s -w" -mod=vendor)
	ego build "${out[@]}" -o bin/amazon-ssm-agent core/agent.go core/agent_unix.go core/agent_parser.go
	ego build "${out[@]}" -o bin/ssm-agent-worker agent/agent.go agent/agent_unix.go agent/agent_parser.go
	ego build "${out[@]}" -o bin/ssm-document-worker agent/framework/processor/executer/outofproc/worker/main.go
	ego build "${out[@]}" -o bin/ssm-session-worker agent/framework/processor/executer/outofproc/sessionworker/main.go
	ego build "${out[@]}" -o bin/ssm-session-logger agent/session/logging/main.go
}

src_install() {
	# The updater and ssm-cli are not installed: updates come from Portage
	dobin bin/*
	insinto /etc/amazon/ssm
	doins amazon-ssm-agent.json.template
	newins seelog_unix.xml seelog.xml.template
	systemd_dounit packaging/linux/amazon-ssm-agent.service
	systemd_install_dropin amazon-ssm-agent.service "${FILESDIR}/upheld.conf"
	keepdir /var/lib/amazon/ssm
	dodoc README.md RELEASENOTES.md NOTICE.md
}

pkg_postinst() {
	# An agent that is enabled already gets the new [Install] section too. It takes effect at the next start of the
	# system
	if systemctl --root="${ROOT:-/}" --quiet is-enabled amazon-ssm-agent.service 2>/dev/null; then
		systemctl --root="${ROOT:-/}" enable amazon-ssm-agent.service
	fi
	if [[ -z ${REPLACING_VERSIONS} && -e ${EROOT}/etc/systemd/system/amazon-ssm-agent.service ]]; then
		elog "The unit file in /etc/systemd/system stays in use. It starts the same binary."
	fi
}
