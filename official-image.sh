#!/bin/bash
# Registers the official Gentoo cloud image as an AMI in the primary build Region.
# It is written directly into an EBS snapshot, without VM Import/Export, bucket or service role.
# Usage: official-image.sh amd64 | arm64      needs qemu-img and python3 with boto3
set -euo pipefail
cd "$(dirname "$0")"
. scripts/settings.sh
require CREATED_BY PURPOSE OWNER PRIMARY
export AWS_REGION=$PRIMARY AWS_DEFAULT_REGION=$PRIMARY AWS_PAGER=""      # AWS CloudShell sets AWS_REGION, the AWS CLI prefers it
die() { echo "$*" >&2; exit 1; }
case ${1:-} in amd64) arch=x86_64 ;; arm64) arch=arm64 ;; *) die "Usage: $0 amd64 | arm64" ;; esac
command -v qemu-img >/dev/null || die "qemu-img is missing. In AWS CloudShell: sudo dnf install -y qemu-img"
python3 -c 'import boto3' 2>/dev/null || die "boto3 is missing: python3 -m pip install --user boto3"
RELEASE_KEY=13EBBDBEDE7A12775DFDB1BABB572E0E2D182910      # Gentoo Automated Weekly Release Key
scripts=$PWD/scripts
dir=${WORK:-${TMPDIR:-/tmp}/gentoo-image}; mkdir -p "$dir"; cd "$dir"      # needs about 8 GB

base=https://distfiles.gentoo.org/releases/$1/autobuilds
rel=$(curl -fsSL "$base/latest-di-$1-cloudinit.txt" | awk '/\.qcow2 [0-9]+/{print $1; exit}')
img=$(basename "$rel"); echo "== $img"
curl -fsSL -O "$base/$rel" -O "$base/$rel.asc"
# the key comes from a Gentoo server, the fingerprint is checked here
gpg=$(mktemp -d); trap 'rm -rf "$gpg"' EXIT
curl -fsSL -o "$gpg/keys" https://qa-reports.gentoo.org/output/service-keys.gpg
gpg --homedir "$gpg" --batch --quiet --import "$gpg/keys" 2>/dev/null || true
gpg --homedir "$gpg" --batch --status-fd 1 --verify "$img.asc" "$img" > "$gpg/status" 2>/dev/null || true
grep -q "VALIDSIG .*$RELEASE_KEY\$" "$gpg/status" || die "$img is not signed by the Gentoo release key"
echo "== signature is valid, write the snapshot"
qemu-img convert -f qcow2 -O raw "$img" image.raw; rm -f "$img" "$img.asc"
name=${img%.qcow2}
snap=$(python3 "$scripts/write-snapshot" image.raw "Official Gentoo image $img" "$(tags "$name" x | jq -c '.[0].Tags')"); rm -f image.raw
echo "snapshot: $snap"
until aws ec2 wait snapshot-completed --snapshot-ids "$snap" 2>/dev/null; do sleep 5; done
ami=$(aws ec2 register-image --name "$name-$(date -u +%Y%m%d%H%M)" --description "Official Gentoo image $img" \
  --architecture "$arch" --boot-mode uefi --virtualization-type hvm --ena-support --imds-support v2.0 --root-device-name /dev/xvda \
  --block-device-mappings "DeviceName=/dev/xvda,Ebs={SnapshotId=$snap,VolumeSize=30,VolumeType=gp3,DeleteOnTermination=true}" \
  --tag-specifications "$(tags "$name" image)" --query ImageId --output text)
echo "image: $ami"; echo "Next: bash ami.sh launch $ami official"
