#!/bin/bash
# Builds an AMI from the packages of a minimal target. scripts/minimal-image runs on a client of this target through SSM Run Command.
# Usage: minimal-ami.sh REGION INSTANCE_ID
set -euo pipefail
cd "$(dirname "$0")"
[ $# -eq 2 ] || { echo "Usage: $0 REGION INSTANCE_ID" >&2; exit 1; }
. scripts/settings.sh
require CREATED_BY PURPOSE OWNER
export AWS_REGION=$1 AWS_DEFAULT_REGION=$1 AWS_PAGER=""; id=$2

die() { echo "$*" >&2; exit 1; }
run() { # SCRIPT, runs it on the instance and prints its output
  local cmd status
  cmd=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript --query Command.CommandId --output text \
    --parameters "$(jq -nc --arg s "$(gzip -c <<<"$1" | base64 -w0)" '{executionTimeout:["3600"],commands:["echo \($s) | base64 -d | gzip -d | bash"]}')")
  while sleep 3; do
    status=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" --query Status --output text 2>/dev/null) || continue
    case $status in Pending|InProgress|Delayed) ;; *) break ;; esac
  done
  aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" --query '[StandardOutputContent,StandardErrorContent]' --output text
  [ "$status" = Success ] || die "The command on the instance ended with status $status"
}

read -r zone arch < <(aws ec2 describe-instances --instance-ids "$id" --query 'Reservations[0].Instances[0].[Placement.AvailabilityZone,Architecture]' --output text)
target=$(run '. /etc/gentoo-client.conf; echo "$TARGET"' | head -1 | tr -d '[:space:]')
[[ $target =~ ^[a-z0-9]+-minimal ]] || die "$id is a client of ${target:-no target}, not of a minimal target"

volume=$(aws ec2 create-volume --availability-zone "$zone" --size 2 --volume-type gp3 \
  --tag-specifications "$(tags "gentoo-$target" volume)" --query VolumeId --output text)
trap 'aws ec2 detach-volume --force --volume-id "$volume" >/dev/null 2>&1 || true; aws ec2 wait volume-available --volume-ids "$volume"; aws ec2 delete-volume --volume-id "$volume"' EXIT
aws ec2 wait volume-available --volume-ids "$volume"
aws ec2 attach-volume --volume-id "$volume" --instance-id "$id" --device /dev/sdm --query State --output text
echo "== $target: installing the packages on $volume"
out=$(run "set -e; d=/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${volume/-/}
for _ in \$(seq 30); do [ ! -e \$d ] || break; sleep 1; done
base64 -d > /usr/local/sbin/minimal-image <<'S'
$(base64 scripts/minimal-image)
S
chmod 755 /usr/local/sbin/minimal-image; gentoo-client-sync
minimal-image \$(readlink -f \$d) > /var/log/minimal-image.log 2>&1 || { tail -40 /var/log/minimal-image.log; exit 1; }
grep -aE '^(==|packages:|kernel:|missing)' /var/log/minimal-image.log") || { echo "$out"; exit 1; }
echo "$out"
grep -q '^missing libraries: none' <<<"$out" || die "The image is not complete"
kernel=$(sed -n 's/^kernel: //p' <<<"$out"); [ -n "$kernel" ]

aws ec2 detach-volume --volume-id "$volume" --query State --output text
aws ec2 wait volume-available --volume-ids "$volume"
name="gentoo-$target-${kernel%%-*}-$(date -u +%Y%m%d%H%M)"
snapshot=$(aws ec2 create-snapshot --volume-id "$volume" --description "$name" --tag-specifications "$(tags "$name" snapshot)" --query SnapshotId --output text)
until aws ec2 wait snapshot-completed --snapshot-ids "$snapshot"; do :; done
ami=$(aws ec2 register-image --name "$name" --description "Gentoo $target, kernel $kernel" --architecture "$arch" --virtualization-type hvm \
  --boot-mode uefi --ena-support --imds-support v2.0 --tpm-support v2.0 --root-device-name /dev/xvda \
  --block-device-mappings "DeviceName=/dev/xvda,Ebs={SnapshotId=$snapshot,VolumeType=gp3,DeleteOnTermination=true}" \
  --tag-specifications "$(tags "$name" image)" --query ImageId --output text)
echo "image: $ami ($name)"
