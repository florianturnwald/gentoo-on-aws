#!/bin/bash
# Creates the distfiles for the agents in overlay/ and stores them in the package buckets: CloudWatch agent and SSM Agent.
# The build servers reach the internet only over IPv6 and github.com has no IPv6 address. Portage also builds without network access.
# Usage: sources.sh create | upload
set -euo pipefail
cd "$(dirname "$0")"
die() { echo "$*" >&2; exit 1; }

NAME=amazon-cloudwatch-agent
PKG=$PWD/overlay/app-admin/$NAME
WORK=${WORK:-${TMPDIR:-/tmp}/gentoo-sources}      # outside of the home directory, CloudShell has only 1 GB there
ebuilds=("$PKG/$NAME"-*.ebuild)
[ ${#ebuilds[@]} -eq 1 ] && [ -f "${ebuilds[0]}" ] || die "Expected exactly one ebuild in $PKG"
P=$(basename "${ebuilds[0]}" .ebuild); VERSION=${P#"$NAME-"}
FILES=("$P.tar.gz" "$P-vendor.tar.xz")
# the archive of the SSM Agent contains its Go modules, so it is only downloaded and compared with the Manifest
SSM_PKG=$PWD/overlay/app-admin/amazon-ssm-agent
ebuilds=("$SSM_PKG"/amazon-ssm-agent-*.ebuild)
[ ${#ebuilds[@]} -eq 1 ] && [ -f "${ebuilds[0]}" ] || die "Expected exactly one ebuild in $SSM_PKG"
SSM=$(basename "${ebuilds[0]}" .ebuild); SSM=${SSM%-r[0-9]*}.tar.gz

ssm_ok() { [ -s "$WORK/$SSM" ] && [ "$(manifest "$SSM")" = "$(cat "$SSM_PKG/Manifest")" ]; }

manifest() { # FILE..., prints the Manifest entries
  local f
  for f; do
    echo "DIST $f $(stat -c %s "$WORK/$f") BLAKE2B $(b2sum < "$WORK/$f" | cut -d' ' -f1) SHA512 $(sha512sum < "$WORK/$f" | cut -d' ' -f1)"
  done | LC_ALL=C sort
}

case ${1:-} in
  create)    # downloads the source and its Go modules, no code is compiled here
    command -v go >/dev/null || die "Go is missing. On Amazon Linux and in CloudShell: sudo dnf install -y golang"
    mkdir -p "$WORK"; rm -rf "${WORK:?}/src"; mkdir "$WORK/src"
    [ "$(df -Pm "$WORK" | awk 'END{print $4}')" -ge "${MIN_FREE:-8000}" ] || die "Less than ${MIN_FREE:-8000} MB free in $WORK, set WORK to another directory"
    echo "== source of version $VERSION"
    [ -s "$WORK/${FILES[0]}" ] || { curl -fsSL -o "$WORK/part" "https://github.com/aws/$NAME/archive/refs/tags/v$VERSION.tar.gz"; mv "$WORK/part" "$WORK/${FILES[0]}"; }
    tar -xzf "$WORK/${FILES[0]}" -C "$WORK/src"
    echo "== Go modules, checked against go.sum and the Go checksum database"
    (
      cd "$WORK/src/$P"
      export GOPATH="$WORK/go" GOCACHE="$WORK/go-build" GOFLAGS=-modcacherw GOTOOLCHAIN=auto GOWORK=off
      # the Go package of Amazon Linux uses neither the module proxy nor the checksum database by default
      export GOPROXY=${GOPROXY:-https://proxy.golang.org,direct} GOSUMDB=${GOSUMDB:-sum.golang.org}
      go version
      go mod vendor
      [ -s vendor/modules.txt ] || die "go mod vendor has created no modules"
    )
    echo "== archive"
    # fixed order, owner and time: the same input gives the same archive
    tar -C "$WORK/src" --sort=name --owner=0 --group=0 --numeric-owner --mtime='2000-01-01 00:00:00Z' --format=gnu \
      -cf - "$P/vendor" | xz -6 -T1 > "$WORK/part"
    mv "$WORK/part" "$WORK/${FILES[1]}"
    rm -rf "${WORK:?}/src" "${WORK:?}/go" "${WORK:?}/go-build"
    manifest "${FILES[@]}" > "$PKG/Manifest"
    echo "== $SSM"
    if ! ssm_ok; then
      v=${SSM#amazon-ssm-agent-}; curl -fsSL -o "$WORK/$SSM" "https://github.com/aws/amazon-ssm-agent/archive/refs/tags/${v%.tar.gz}.tar.gz"
      # after you have renamed the ebuild for a new version, the Manifest gets its checksums now
      grep -q "^DIST $SSM " "$SSM_PKG/Manifest" || manifest "$SSM" > "$SSM_PKG/Manifest"
      ssm_ok || die "$SSM does not match the Manifest"
    fi
    ls -lh "$WORK"; echo "Next: bash $0 upload" ;;
  upload)    # to both build Regions, the prefix distfiles/ is not replicated
    . scripts/settings.sh
    require PRIMARY SECOND
    export AWS_PAGER=""
    for f in "${FILES[@]}" "$SSM"; do [ -s "$WORK/$f" ] || die "$WORK/$f does not exist, run: bash $0 create"; done
    [ "$(manifest "${FILES[@]}")" = "$(cat "$PKG/Manifest" 2>/dev/null)" ] || die "The archives do not match $PKG/Manifest, run: bash $0 create"
    ssm_ok || die "$SSM does not match the Manifest"
    account=$(aws sts get-caller-identity --query Account --output text)
    for r in "$PRIMARY" "$SECOND"; do
      [ "$r" != none ] || continue
      for f in "${FILES[@]}" "$SSM"; do aws s3 cp --region "$r" --only-show-errors "$WORK/$f" "s3://gentoo-packages-$account-$r/distfiles/$f"; done
      aws s3 ls --region "$r" "s3://gentoo-packages-$account-$r/distfiles/amazon-"
    done
    echo "Next: bash deploy.sh config TARGET" ;;
  *) die "Usage: $0 create | upload" ;;
esac
