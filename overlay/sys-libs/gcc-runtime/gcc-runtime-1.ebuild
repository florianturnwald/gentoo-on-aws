# Copyright 2026 Florian Turnwald
# Distributed under the terms of the MIT No Attribution License (MIT-0)

EAPI=8

inherit toolchain-funcs

DESCRIPTION="libgcc_s of the installed GCC for images without a compiler"
HOMEPAGE="https://gcc.gnu.org/"
S="${WORKDIR}"

LICENSE="GPL-3+ LGPL-3+ gcc-runtime-library-exception-3.1"
SLOT="0"
KEYWORDS="amd64 arm64"
RESTRICT="strip"

BDEPEND="sys-devel/gcc"

QA_PREBUILT="*"

src_install() {
	# glibc loads this library when a thread is cancelled or ends with pthread_exit
	local lib
	lib=$(readlink -f "$($(tc-getCC) -print-file-name=libgcc_s.so.1)") || die
	[[ -s ${lib} ]] || die "libgcc_s.so.1 not found"
	exeinto "/usr/$(get_libdir)"
	newexe "${lib}" libgcc_s.so.1
}
