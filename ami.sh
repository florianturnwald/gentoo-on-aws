#!/bin/bash
# Builds the Gentoo AMI of the build servers and clients in the private VPC of the primary build Region.
# Usage: ami.sh launch BASE_AMI [official] | prepare | status | image | copy AMI REGION | cleanup
set -euo pipefail
NAME=gentoo-ami-build
cd "$(dirname "$0")"
. scripts/settings.sh
require CREATED_BY PURPOSE OWNER PRIMARY
export AWS_REGION=$PRIMARY AWS_DEFAULT_REGION=$PRIMARY AWS_PAGER=""      # CloudShell sets AWS_REGION, the AWS CLI prefers it

die() { echo "$*" >&2; exit 1; }
export_value() { aws cloudformation list-exports --query "Exports[?Name=='$1'].Value" --output text; }
instance() {
  local id
  id=$(aws ec2 describe-instances --filters "Name=tag:Name,Values=$NAME" \
    Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId' --output text)
  [ -n "$id" ] || die "No instance $NAME found, run: bash $0 launch BASE_AMI"
  [ "$(wc -w <<<"$id")" -eq 1 ] || die "More than one instance $NAME: $id"
  echo "$id"
}

case ${1:-} in
  launch)
    { [ $# -eq 2 ] || { [ $# -eq 3 ] && [ "$3" = official ]; }; } || die "Usage: $0 launch BASE_AMI [official]"
    require PROFILE
    read -r arch dev < <(aws ec2 describe-images --image-ids "$2" --query 'Images[0].[Architecture,RootDeviceName]' --output text)
    if [ "$arch" = x86_64 ]; then type=t3.large; else type=t4g.large; fi
    # the image of official-image.sh has no SSM Agent yet, cloud-init installs it at the first boot
    userdata=(); [ $# -eq 2 ] || userdata=(--user-data file://scripts/first-boot)
    id=$(aws ec2 run-instances --image-id "$2" --instance-type "${INSTANCE_TYPE:-$type}" ${userdata[@]+"${userdata[@]}"} \
      --subnet-id "$(export_value Gentoo-Private-SubnetA)" --security-group-ids "$(export_value Gentoo-SG-Build)" \
      --iam-instance-profile "Name=$PROFILE" --metadata-options HttpTokens=required \
      --block-device-mappings "DeviceName=$dev,Ebs={VolumeSize=30,VolumeType=gp3}" \
      --tag-specifications "$(tags $NAME instance volume network-interface)" \
      --query 'Instances[0].InstanceId' --output text)
    echo "instance: $id"
    for _ in $(seq 60); do
      ping=$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$id" \
        --query 'InstanceInformationList[0].PingStatus' --output text)
      echo "SSM: $ping"; [ "$ping" != Online ] || exit 0; sleep 10
    done
    die "The instance does not reach SSM" ;;
  prepare)
    id=$(instance)
    archive=$(tar -C scripts -cz prepare-ami gentoo-build-worker gentoo-client-sync gentoo-client-update | base64 -w0)
    aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript --comment gentoo-ami-prepare \
      --parameters "$(jq -nc --arg a "$archive" '{executionTimeout:["7200"],commands:[
        "set -e","mkdir -p /root/gentoo-ami","echo \($a) | base64 -d | tar -xz -C /root/gentoo-ami","bash /root/gentoo-ami/prepare-ami"]}')" \
      --query Command.CommandId --output text
    echo "Started on $id, it continues without this session. Next: bash $0 status" ;;
  status)
    id=$(instance)
    echo "instance: $id $(aws ec2 describe-instances --instance-ids "$id" --query 'Reservations[0].Instances[0].State.Name' --output text)"
    cmd=$(aws ssm list-commands --instance-id "$id" --query "sort_by(Commands[?Comment=='gentoo-ami-prepare'],&RequestedDateTime)[-1].CommandId" --output text)
    [ "$cmd" != None ] || die "Not prepared yet, run: bash $0 prepare"
    aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
      --query '[Status,StandardOutputContent,StandardErrorContent]' --output text ;;
  image)
    id=$(instance)
    cmd=$(aws ssm list-commands --instance-id "$id" --query "sort_by(Commands[?Comment=='gentoo-ami-prepare'],&RequestedDateTime)[-1].Status" --output text)
    [ "$cmd" = Success ] || die "The preparation is not complete (status: $cmd), see: bash $0 status"
    aws ec2 wait instance-stopped --instance-ids "$id"
    arch=$(aws ec2 describe-instances --instance-ids "$id" --query 'Reservations[0].Instances[0].Architecture' --output text)
    name="gentoo-$arch-build-$(date -u +%Y%m%d%H%M)"
    ami=$(aws ec2 create-image --instance-id "$id" --name "$name" --description "Gentoo with AWS CLI, build worker and client script" \
      --tag-specifications "$(tags "$name" image snapshot)" --query ImageId --output text)
    echo "image: $ami ($name)"
    aws ec2 wait image-available --image-ids "$ami"
    echo "The image is available. Remove the instance with: bash $0 cleanup" ;;
  copy)
    [ $# -eq 3 ] || die "Usage: $0 copy AMI REGION"
    name=$(aws ec2 describe-images --image-ids "$2" --query 'Images[0].Name' --output text)
    ami=$(aws ec2 copy-image --region "$3" --source-region "$AWS_DEFAULT_REGION" --source-image-id "$2" --name "$name" \
      --tag-specifications "$(tags "$name" image snapshot)" --query ImageId --output text)
    echo "image: $ami in $3, available in a few minutes" ;;
  cleanup)
    aws ec2 terminate-instances --instance-ids "$(instance)" --query 'TerminatingInstances[].[InstanceId,CurrentState.Name]' --output text ;;
  *) die "Usage: $0 launch BASE_AMI [official] | prepare | status | image | copy AMI REGION | cleanup" ;;
esac
