#!/bin/bash
# Gentoo on EC2 (arm64) with the root file system on FSx for NetApp ONTAP, and its move to another Availability Zone.
# Needs the stack gentoo-infrastructure in this Region (03-client-region.yaml or 01-build-region.yaml).
# Usage: fsx-root.sh REGION stack AMI          file system, subnets and helper instance, AMI: your Gentoo AMI for arm64
#                                              ZONES="us-west-2a us-west-2c" chooses the zones, INSTANCE_TYPE the Graviton type
#        fsx-root.sh REGION prepare            packages on the helper instance, LUN and igroups
#        fsx-root.sh REGION copy               copies the Gentoo of the helper instance to the LUN, deletes everything on it
#        fsx-root.sh REGION start a|b          starts the instance in this zone, it waits until the LUN is mapped to it
#        fsx-root.sh REGION move a|b|helper    takes the LUN away from the others and maps it to this instance
#        fsx-root.sh REGION show a|b|helper    paths and root file system of an instance, or the LUN
#        fsx-root.sh REGION counter a|b        test service that writes one line per second to the root file system
#        fsx-root.sh REGION outage path|zone|off    network ACLs: only the path to the file server in zone A, all of zone A, normal
set -euo pipefail
cd "$(dirname "$0")"
[ $# -ge 2 ] || { sed -n '4,13s/^# \?//p' "$0" >&2; exit 1; }
. scripts/settings.sh
require CREATED_BY PURPOSE OWNER
export AWS_REGION=$1 AWS_DEFAULT_REGION=$1 AWS_PAGER=""
stack=gentoo-fsx-root iqn=iqn.2026-12.example.gentoo

die() { echo "$*" >&2; exit 1; }
output() { aws cloudformation describe-stacks --stack-name $stack --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
instance() { # NAME
  [ "$1" != helper ] || { output HelperInstanceId; return; }
  aws ec2 describe-instances --filters "Name=tag:Name,Values=gentoo-root-$1" Name=instance-state-name,Values=pending,running,stopping,stopped \
    --query 'Reservations[].Instances[].InstanceId' --output text
}
run() { # NAME SCRIPT, runs it on the instance and prints its output
  local id cmd status=
  id=$(instance "$1"); [ -n "$id" ] || die "There is no instance $1"
  cmd=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript --query Command.CommandId --output text \
    --parameters "$(jq -nc --arg s "$(gzip -c <<<"$2" | base64 -w0)" '{executionTimeout:["3600"],commands:["echo \($s) | base64 -d | gzip -d | bash"]}')")
  while sleep 3; do
    status=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" --query Status --output text 2>/dev/null) || continue
    case $status in Pending|InProgress|Delayed) ;; *) break ;; esac
  done
  aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" --query '[StandardOutputContent,StandardErrorContent]' --output text
  [ "$status" = Success ] || die "The command on the instance ended with status $status"
}
user_data() { # a|b, one MIME archive: iPXE reads the part x-ipxe, cloud-init the shell script
  local ip1 ip2 target b=GENTOO-IPXE
  read -r ip1 ip2 target < <(run helper 'lunctl target')
  [ -n "$target" ] || die "No answer from the helper instance"
  [ "$1" = a ] || { local ip=$ip1; ip1=$ip2 ip2=$ip; }      # the file server in the own zone comes first
  cat <<M
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="$b"

--$b
Content-Type: text/x-ipxe; charset="us-ascii"

#!ipxe
set initiator-iqn $iqn:$1
:retry
echo Booting from the LUN as \${initiator-iqn}
sanboot iscsi:$ip1::::$target iscsi:$ip2::::$target || echo The LUN is not available
sleep 10
goto retry

--$b
Content-Type: text/x-shellscript; charset="us-ascii"

#!/bin/bash
# SSM Agent: use the dual-stack endpoints, the subnet has no IPv4 route to the internet
python3 - <<'PY'
import json
d = "/etc/amazon/ssm/"
c = json.load(open(d + "amazon-ssm-agent.json.template"))
c.setdefault("Agent", {}).update({"Region": "$AWS_REGION", "UseDualStackEndpoint": True})
json.dump(c, open(d + "amazon-ssm-agent.json", "w"), indent=4)
PY
systemctl restart amazon-ssm-agent

--$b--
M
}
zones_with() { # INSTANCE_TYPE, prints the Availability Zones of the Region that offer it, without Local Zones
  comm -12 <(aws ec2 describe-availability-zones --filters Name=zone-type,Values=availability-zone Name=state,Values=available \
      --query 'AvailabilityZones[].ZoneName' --output text | tr '\t' '\n' | sort) \
    <(aws ec2 describe-instance-type-offerings --location-type availability-zone --filters "Name=instance-type,Values=$1" \
      --query 'InstanceTypeOfferings[].Location' --output text | tr '\t' '\n' | sort) | xargs
}
use_acl() { # SUBNET ACL
  local a
  a=$(aws ec2 describe-network-acls --filters "Name=association.subnet-id,Values=$1" \
    --query "NetworkAcls[0].Associations[?SubnetId=='$1'].NetworkAclAssociationId" --output text)
  aws ec2 replace-network-acl-association --association-id "$a" --network-acl-id "$2" > /dev/null
}

case "$2 ${3:-}" in
  "stack ami-"*)
    read -r arch device state < <(aws ec2 describe-images --image-ids "$3" --query 'Images[0].[Architecture,RootDeviceName,State]' --output text)
    [ "$arch $state" = "arm64 available" ] || die "$3 is not an available AMI for arm64 in $AWS_REGION"
    # The names of the zones differ between accounts, and not every zone offers every type. An existing stack keeps its values
    placement=()
    if ! aws cloudformation describe-stacks --stack-name $stack > /dev/null 2>&1; then
      type=${INSTANCE_TYPE:-t9g.small}; read -r za zb _ <<<"${ZONES:-$(zones_with "$type")}"
      if [ -z "$zb" ] && [ -z "${INSTANCE_TYPE:-}" ]; then type=t4g.small; read -r za zb _ <<<"${ZONES:-$(zones_with "$type")}"; fi
      [ -n "$zb" ] || die "Less than two zones in $AWS_REGION offer $type"
      echo "$type in $za and $zb"; placement=("ZoneA=$za" "ZoneB=$zb" "HelperInstanceType=$type")
    fi
    # helper instance, A and B have 2 vCPUs each and run at the same time. The default quota of a new account is 5
    quota=$(aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A --query Quota.Value --output text 2>/dev/null) || quota=
    [[ ! $quota =~ ^[0-9]+ ]] || [ "${quota%.*}" -ge 6 ] || echo "Your quota for On-Demand Standard instances is ${quota%.*} vCPUs. The test needs 6, request an increase before you start instance B" >&2
    # the first two /24 networks of the VPC belong to its own subnets, this stack takes the third one
    cidr=$(aws cloudformation describe-stacks --stack-name gentoo-infrastructure \
      --query "Stacks[0].Outputs[?ExportName=='Gentoo-VPC-Cidr'].OutputValue" --output text)
    IFS=./ read -r a b c _ bits <<<"$cidr"
    [[ ${bits:-} =~ ^[0-9]+$ ]] && [ "$bits" -le 22 ] || die "The VPC of gentoo-infrastructure (${cidr:-not found}) has no room for a third /24 network"
    net=$a.$b.$((c + 2))
    aws cloudformation deploy --stack-name $stack --template-file cloudformation/10-fsx-root.yaml --capabilities CAPABILITY_IAM \
      --no-fail-on-empty-changeset ${EXTRA_TAG:+--tags "$EXTRA_TAG"} \
      --parameter-overrides "TagCreatedBy=$CREATED_BY" "TagPurpose=$PURPOSE" "TagOwner=$OWNER" "HelperImageId=$3" "HelperRootDevice=$device" CreateFileSystem=yes "${placement[@]}" \
      "Ec2ACidr=$net.0/27" "Ec2BCidr=$net.32/27" "FsxACidr=$net.64/27" "FsxBCidr=$net.96/27" "EndpointCidr=$net.192/26" ;;
  "prepare ")
    # the helper instance has no IPv4 route to this bucket, so the certificates come from here
    ca=$(curl -fsSL "https://fsx-aws-certificates.s3.amazonaws.com/bundle-$AWS_REGION.pem")
    run helper "set -e
printf '%s\n' FILE_SYSTEM=$(output FileSystemId) REGION=$AWS_REGION SECRET=$(output AdminSecretArn) CA_FILE=/etc/ssl/fsx-ca.pem > /etc/lunctl.conf
cat > /etc/ssl/fsx-ca.pem <<'C'
$ca
C
base64 -d > /usr/local/sbin/lunctl <<'C'
$(base64 fsx-root/lunctl)
C
base64 -d > /usr/local/sbin/copy-root <<'C'
$(base64 fsx-root/copy-root)
C
base64 -d > /usr/local/sbin/prepare-helper <<'C'
$(base64 fsx-root/prepare-helper)
C
chmod 755 /usr/local/sbin/{lunctl,copy-root,prepare-helper}
prepare-helper > /var/log/prepare-helper.log 2>&1 || { tail -40 /var/log/prepare-helper.log; exit 1; }
lunctl setup" ;;
  "copy ")
    run helper 'set -e; lunctl map helper; copy-root > /var/log/copy-root.log 2>&1 || { tail -40 /var/log/copy-root.log; exit 1; }
grep -vE "^(done|Generating|Found|Adding|Warning|Check)" /var/log/copy-root.log' ;;
  "start a"|"start b")
    id=$(instance "$3")
    if [ -n "$id" ]; then aws ec2 start-instances --instance-ids "$id" --query 'StartingInstances[].[InstanceId,CurrentState.Name]' --output text; exit; fi
    # the public AMI of the iPXE project
    ami=$(aws ec2 describe-images --owners 833372943033 --filters 'Name=name,Values=iPXE *' Name=architecture,Values=arm64 \
      --query 'sort_by(Images,&CreationDate)[-1].ImageId' --output text)
    [[ $ami = ami-* ]] || die "No AMI of the iPXE project found in $AWS_REGION. If your account uses Allowed AMIs, allow the owner 833372943033"
    data=$(mktemp); trap 'rm -f "$data"' EXIT; user_data "$3" > "$data"
    aws ec2 run-instances --image-id "$ami" --instance-type "${INSTANCE_TYPE:-$(output InstanceType)}" --subnet-id "$(output "SubnetEc2${3^^}")" \
      --security-group-ids "$(output SecurityGroupId)" --iam-instance-profile "Name=$(output InstanceProfile)" \
      --metadata-options HttpTokens=required,HttpEndpoint=enabled --user-data "file://$data" \
      --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=1,VolumeType=gp3,Encrypted=true,DeleteOnTermination=true}' \
      --tag-specifications "$(tags "gentoo-root-$3" instance volume)" --query 'Instances[0].InstanceId' --output text ;;
  "move a"|"move b"|"move helper")
    run helper "lunctl map $3; lunctl show" ;;
  "show helper")
    run helper 'lunctl show' ;;
  "show a"|"show b")
    run "$3" 'echo "$(cloud-init query availability_zone) $(cloud-init query instance_id) $(uname -r)"
findmnt -no SOURCE,FSTYPE,OPTIONS /; echo; lsblk -o NAME,SIZE,TYPE,TRAN,MOUNTPOINTS; echo; multipath -ll; echo
cat /etc/iscsi/initiatorname.iscsi; iscsiadm -m session; [ ! -e /root/counter.log ] || tail -n3 /root/counter.log' ;;
  "counter a"|"counter b")
    run "$3" "cat > /usr/local/sbin/counter <<'C'
#!/bin/bash
# Writes one line per second to the root file system and waits until it is on the LUN
f=/root/counter.log where=\$(cloud-init query availability_zone)\ \$(cloud-init query instance_id) n=\$(tail -n1 \$f 2>/dev/null | cut -d' ' -f1)
while sleep 1; do n=\$((\${n:-0}+1)); echo \"\$n \$where\" >> \$f && sync -d \$f; done
C
chmod 755 /usr/local/sbin/counter
printf '%s\n' '[Unit]' 'After=cloud-init.target' '[Service]' 'ExecStart=/usr/local/sbin/counter' '[Install]' 'WantedBy=cloud-init.target' > /etc/systemd/system/counter.service
systemctl daemon-reload; systemctl enable --now counter; sleep 4; tail -n3 /root/counter.log" ;;
  "outage path"|"outage zone"|"outage off")
    ec2=$(output SubnetEc2A) fsx=$(output SubnetFsxA)
    default=$(aws ec2 describe-network-acls --filters Name=default,Values=true "Name=association.subnet-id,Values=$(output SubnetEc2B)" \
      --query 'NetworkAcls[0].NetworkAclId' --output text)
    case $3 in
      path) use_acl "$ec2" "$(output AclWithoutFsxA)"; use_acl "$fsx" "$default" ;;
      zone) use_acl "$ec2" "$(output AclIsolated)"; use_acl "$fsx" "$(output AclFsxAOutage)" ;;
      off)  use_acl "$ec2" "$default"; use_acl "$fsx" "$default" ;;
    esac
    aws ec2 describe-network-acls --filters "Name=association.subnet-id,Values=$ec2,$fsx" \
      --query "NetworkAcls[].[Tags[?Key=='Name'].Value|[0]||'default',join(' ',Associations[?SubnetId=='$ec2'||SubnetId=='$fsx'].SubnetId)]" --output text ;;
  *) sed -n '4,13s/^# \?//p' "$0" >&2; exit 1 ;;
esac
