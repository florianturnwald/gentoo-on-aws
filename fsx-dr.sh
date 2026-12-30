#!/bin/bash
# Disaster recovery of a Gentoo server (arm64) in another Region: root LUN on FSx for NetApp ONTAP, SnapMirror, on request a Nitro Enclave.
# Usage: fsx-dr.sh PRIMARY DR COMMAND      for example: fsx-dr.sh us-west-2 eu-north-1 stack
#   stack        both Regions: VPC, Single-AZ file system and a function for the ONTAP REST API
#   helper AMI   helper instance in the primary Region, AMI: your Gentoo AMI for arm64
#   prepare      packages and files on the helper instance
#   key          only with ENCLAVE=yes: image of the enclave, KMS key and its replica
#   copy         creates the root LUN and copies the Gentoo of the helper instance to it, deletes everything on it
#   start        starts the server in the primary Region
#   signer       only with ENCLAVE=yes: creates the signing key in the enclave and enables the service
#   peer         VPC peering, cluster peering and SVM peering
#   mirror       DP volume and SnapMirror relationship with the schedule 5min
#   show         SnapMirror relationship, LUNs and root file system of the servers
#   failover     breaks the mirror, maps the LUN and starts the server in the DR Region. Uses nothing in the primary Region
#   clean        deletes all of this in both Regions
# ENCLAVE=yes needs an AMI with app-admin/aws-nitro-enclaves-cli. INSTANCE_TYPE, ZONE_PRIMARY and ZONE_DR change the defaults
set -euo pipefail
cd "$(dirname "$0")"
usage() { sed -n '3,17s/^# \?//p' "$0" >&2; exit 1; }
[ $# -ge 3 ] || usage
. scripts/settings.sh
require CREATED_BY PURPOSE OWNER
export AWS_PAGER=""
A=$1 B=$2 command=$3 stack=gentoo-fsx-dr iqn=iqn.2026-12.example.gentoo
declare -A cidr=([$A]=10.70.0.0/24 [$B]=10.71.0.0/24) svm=([$A]=gentoo [$B]=gentoo-dr) volume=([$A]=gentoo_lun [$B]=gentoo_dr)
[ "$A" != "$B" ] || { echo "The DR Region has to be another one" >&2; exit 1; }
ENCLAVE=${ENCLAVE:-no}
if [ "$ENCLAVE" = yes ]; then type=${INSTANCE_TYPE:-m7g.large}; else type=${INSTANCE_TYPE:-t4g.small}; fi
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

die() { echo "$*" >&2; exit 1; }
output() { # REGION KEY [STACK]
  aws cloudformation describe-stacks --region "$1" --stack-name "${3:-$stack}" --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text
}
deploy() { # REGION STACK TEMPLATE PARAMETER...
  aws cloudformation deploy --region "$1" --stack-name "$2" --template-file "cloudformation/$3" --capabilities CAPABILITY_IAM \
    --no-fail-on-empty-changeset ${EXTRA_TAG:+--tags "$EXTRA_TAG"} \
    --parameter-overrides "TagCreatedBy=$CREATED_BY" "TagPurpose=$PURPOSE" "TagOwner=$OWNER" "${@:4}"
}
zone_with() { # REGION INSTANCE_TYPE, prints the first Availability Zone that offers it, without Local Zones
  comm -12 <(aws ec2 describe-availability-zones --region "$1" --filters Name=zone-type,Values=availability-zone Name=state,Values=available \
      --query 'AvailabilityZones[].ZoneName' --output text | tr '\t' '\n' | sort) \
    <(aws ec2 describe-instance-type-offerings --region "$1" --location-type availability-zone --filters "Name=instance-type,Values=$2" \
      --query 'InstanceTypeOfferings[].Location' --output text | tr '\t' '\n' | sort) | head -1
}
invoke() { # REGION EVENT, prints the answer of the function that talks to the ONTAP REST API
  [ -s "$work/$1.pem" ] || curl -fsSL "https://fsx-aws-certificates.s3.amazonaws.com/bundle-$1.pem" > "$work/$1.pem"
  jq -n --rawfile ca "$work/$1.pem" --argjson e "$2" '$e + {ca:$ca}' > "$work/event"
  aws lambda invoke --region "$1" --function-name "$stack-lun" --cli-binary-format raw-in-base64-out \
    --payload "file://$work/event" "$work/answer" > /dev/null
  ! jq -e 'type=="object" and has("errorMessage")' "$work/answer" > /dev/null || die "ONTAP $1: $(jq -r .errorMessage "$work/answer")"
  cat "$work/answer"
}
lun() { invoke "$1" "$(jq -nc --arg m "$2" --arg v "${volume[$1]}" '{map:$m,volume:$v}')"; }      # REGION NAME, "" maps nothing
instance() { # REGION helper|server
  aws ec2 describe-instances --region "$1" --filters "Name=tag:Name,Values=gentoo-dr-$2" Name=instance-state-name,Values=pending,running,stopping,stopped \
    --query 'Reservations[].Instances[].InstanceId' --output text
}
online() { # REGION ID, waits for the SSM Agent
  local _
  for _ in $(seq 100); do
    [ "$(aws ssm describe-instance-information --region "$1" --filters "Key=InstanceIds,Values=$2" \
      --query 'InstanceInformationList[0].PingStatus' --output text)" != Online ] || return 0
    sleep 6
  done
  die "$2 does not reach Systems Manager. See: aws ec2 get-console-output --latest --region $1 --instance-id $2 --output text"
}
run() { # REGION helper|server SCRIPT, runs it on the instance and prints its output
  local id cmd status=
  id=$(instance "$1" "$2"); [ -n "$id" ] || die "There is no $2 in $1"
  cmd=$(aws ssm send-command --region "$1" --instance-ids "$id" --document-name AWS-RunShellScript --query Command.CommandId --output text \
    --parameters "$(jq -nc --arg s "$(gzip -c <<<"$3" | base64 -w0)" '{executionTimeout:["3600"],commands:["echo \($s) | base64 -d | gzip -d | bash"]}')")
  while sleep 3; do
    status=$(aws ssm get-command-invocation --region "$1" --command-id "$cmd" --instance-id "$id" --query Status --output text 2>/dev/null) || continue
    case $status in Pending|InProgress|Delayed) ;; *) break ;; esac
  done
  aws ssm get-command-invocation --region "$1" --command-id "$cmd" --instance-id "$id" --query '[StandardOutputContent,StandardErrorContent]' --output text
  [ "$status" = Success ] || die "The command on the instance ended with status $status"
}
put() { printf 'mkdir -p %s; base64 -d > %s <<'\''C'\''\n%s\nC\n' "$(dirname "$2")" "$2" "$(base64 "$1")"; }      # FILE PATH, writes FILE to PATH on the instance
agent() { cat <<S
#!/bin/bash
# SSM Agent: use the dual-stack endpoints of this Region, the subnet has no IPv4 route to the internet
python3 - <<'PY'
import json
d = "/etc/amazon/ssm/"
c = json.load(open(d + "amazon-ssm-agent.json.template"))
c.setdefault("Agent", {}).update({"Region": "$1", "UseDualStackEndpoint": True})
json.dump(c, open(d + "amazon-ssm-agent.json", "w"), indent=4)
PY
systemctl restart amazon-ssm-agent
S
}
launch() { # REGION helper|server AMI, more arguments
  aws ec2 run-instances --region "$1" --image-id "$3" --instance-type "$type" --subnet-id "$(output "$1" Subnet)" \
    --security-group-ids "$(output "$1" SecurityGroup)" --iam-instance-profile "Name=$(output "$1" InstanceProfile)" \
    --metadata-options HttpTokens=required,HttpEndpoint=enabled --user-data "file://$work/user-data" \
    --tag-specifications "$(tags "gentoo-dr-$2" instance volume)" --query 'Instances[0].InstanceId' --output text "${@:4}"
}
start_server() { # REGION, maps the LUN and starts the server from it, iPXE on 1 GiB EBS
  local r=$1 id ami ip1 ip2 target options=() b=GENTOO-IPXE
  id=$(instance "$r" server); [ -z "$id" ] || die "The server exists already in $r: $id"
  lun "$r" server > "$work/lun"
  read -r ip1 ip2 target < <(jq -r '(.addresses|join(" ")) + " " + .target' "$work/lun"); [ -n "$target" ] || die "No answer from ONTAP in $r"
  ami=$(aws ec2 describe-images --region "$r" --owners 833372943033 --filters 'Name=name,Values=iPXE *' Name=architecture,Values=arm64 \
    --query 'sort_by(Images,&CreationDate)[-1].ImageId' --output text)
  [[ $ami = ami-* ]] || die "No AMI of the iPXE project found in $r. If your account uses Allowed AMIs, allow the owner 833372943033"
  { cat <<M
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="$b"

--$b
Content-Type: text/x-ipxe; charset="us-ascii"

#!ipxe
set initiator-iqn $iqn:server
:retry
echo Booting from the LUN as \${initiator-iqn}
sanboot iscsi:$ip1::::$target iscsi:$ip2::::$target || echo The LUN is not available
sleep 10
goto retry

--$b
Content-Type: text/x-shellscript; charset="us-ascii"

M
    agent "$r"; printf '\n--%s--\n' "$b"; } > "$work/user-data"
  [ "$ENCLAVE" != yes ] || options=(--enclave-options Enabled=true)
  id=$(launch "$r" server "$ami" ${options[@]+"${options[@]}"} \
    --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=1,VolumeType=gp3,Encrypted=true,DeleteOnTermination=true}')
  echo "server in $r: $id"; online "$r" "$id"; echo "Gentoo is up"
}
wait_for() { # TEXT COMMAND..., until the command prints CREATED or AVAILABLE
  local text=$1 s _; shift
  for _ in $(seq 90); do
    s=$("$@"); case $s in *CREATED*|*AVAILABLE*) echo "$text: $s"; return ;; *FAILED*|*MISCONFIGURED*) die "$text: $s" ;; esac; sleep 10
  done
  die "$text: still $s"
}
dp_volume() { # FIELD
  aws fsx describe-volumes --region "$B" --filters "Name=file-system-id,Values=$(output "$B" FileSystem)" --query "Volumes[?Name=='${volume[$B]}'].$1 | [0]" --output text
}
relationship() { # FIELD
  aws fsx describe-snapmirror-relationships --region "$B" --query "SnapmirrorRelationships[?FileSystemId=='$(output "$B" FileSystem)'].$1 | [0]" --output text
}
cluster_peer() { # REGION FIELD
  aws fsx describe-cluster-peers --region "$1" --query "ClusterPeers[?FileSystemId=='$(output "$1" FileSystem)'].$2 | [0]" --output text
}
svm_peer() { # of the SVM in the DR Region
  aws fsx describe-storage-virtual-machine-peers --region "$B" --query "StorageVirtualMachinePeers[?StorageVirtualMachineId=='$(output "$B" Svm)'].Lifecycle | [0]" --output text
}
mirror_state() { invoke "$B" '{"call":["GET","/snapmirror/relationships?fields=state,lag_time,transfer_schedule.name,transfer.state,transfer.end_time",null]}'; }
gone() { # TEXT COMMAND..., until the command prints nothing
  local text=$1 s; shift
  while s=$("$@" 2>/dev/null) && [ -n "$s" ] && [ "$s" != None ]; do sleep 8; done; echo "deleted: $text"
}

case $command in
  stack)
    aws fsx describe-snapmirror-relationships --region "$B" > /dev/null || die "This needs a current AWS CLI and FSx permissions in both Regions"
    za=${ZONE_PRIMARY:-$(zone_with "$A" "$type")} zb=${ZONE_DR:-$(zone_with "$B" "$type")}
    [ -n "$za" ] && [ -n "$zb" ] || die "$type is not offered in both Regions, choose another INSTANCE_TYPE"
    echo "$type in $za and $zb"
    deploy "$A" $stack 11-fsx-dr.yaml "Zone=$za" "Cidr=${cidr[$A]}" "PeerCidr=${cidr[$B]}" "SvmName=${svm[$A]}" NewVolume=yes > "$work/a" 2>&1 & pid=$!
    deploy "$B" $stack 11-fsx-dr.yaml "Zone=$zb" "Cidr=${cidr[$B]}" "PeerCidr=${cidr[$A]}" "SvmName=${svm[$B]}" NewVolume=no
    wait $pid || { cat "$work/a"; exit 1; }; tail -1 "$work/a" ;;
  helper)
    [[ ${4:-} = ami-* ]] || usage
    [ -z "$(instance "$A" helper)" ] || die "The helper instance exists already"
    read -r arch device < <(aws ec2 describe-images --region "$A" --image-ids "$4" --query 'Images[0].[Architecture,RootDeviceName]' --output text)
    [ "$arch" = arm64 ] || die "$4 is not an AMI for arm64"
    agent "$A" > "$work/user-data"
    id=$(launch "$A" helper "$4" --block-device-mappings "DeviceName=$device,Ebs={VolumeSize=30,VolumeType=gp3,Encrypted=true,DeleteOnTermination=true}")
    echo "helper: $id"; online "$A" "$id"; echo "The helper instance is ready" ;;
  prepare)
    { echo "set -e"; for f in prepare-helper copy-root; do put fsx-root/$f /usr/local/sbin/$f; done
      echo 'chmod 755 /usr/local/sbin/{prepare-helper,copy-root}
prepare-helper > /var/log/prepare-helper.log 2>&1 || { tail -40 /var/log/prepare-helper.log; exit 1; }'
      if [ "$ENCLAVE" = yes ]; then
        echo 'command -v nitro-cli > /dev/null || { echo "missing: app-admin/aws-nitro-enclaves-cli"; exit 1; }'
        for f in build-image enclave-key signer.py; do put enclave/$f /root/enclave/$f; done
        put enclave/enclave-signer /usr/local/sbin/enclave-signer; put enclave/enclave-signer.service /etc/systemd/system/enclave-signer.service
        echo 'chmod 755 /usr/local/sbin/enclave-signer /root/enclave/{build-image,enclave-key}
[ -e /etc/nitro_enclaves/allocator.yaml ]; systemctl daemon-reload; systemctl -q enable nitro-enclaves-allocator.service'
      fi
      echo 'echo "The helper instance is prepared"'; } > "$work/script"
    run "$A" helper "$(cat "$work/script")" ;;
  key)
    [ "$ENCLAVE" = yes ] || usage
    pcr0=$(run "$A" helper 'set -e; cd /root/enclave; export HOME=/root; ./build-image signer.py signer.eif > /dev/null; nitro-cli describe-eif --eif-path signer.eif' \
      | grep -oE '"PCR0": "[0-9a-f]{96}"' | cut -d'"' -f4)
    [ -n "$pcr0" ] || die "The image of the enclave was not built"
    echo "PCR0 $pcr0"
    deploy "$A" gentoo-enclave-key-dr 12-enclave-key-dr.yaml "RoleArn=$(output "$A" RoleArn)" "Measurements=$pcr0" "ReplicaRegion=$B"
    deploy "$B" gentoo-enclave-key-dr 12-enclave-key-dr.yaml "RoleArn=$(output "$B" RoleArn)" "Measurements=$pcr0" \
      "PrimaryKeyArn=$(output "$A" KeyArn gentoo-enclave-key-dr)" ;;
  copy)
    lun "$A" helper > "$work/lun"
    run "$A" helper "set -e
printf '#!/bin/bash\necho %s\n' '$(jq -r '(.addresses|join(" ")) + " " + .target' "$work/lun")' > /usr/local/sbin/lunctl; chmod 755 /usr/local/sbin/lunctl
copy-root > /var/log/copy-root.log 2>&1 || { tail -40 /var/log/copy-root.log; exit 1; }
grep -vE '^(done|Generating|Found|Adding|Warning|Check)' /var/log/copy-root.log" ;;
  start) start_server "$A" ;;
  signer)
    [ "$ENCLAVE" = yes ] || usage
    run "$A" server 'set -e; cd /root/enclave; export HOME=/root AWS_USE_DUALSTACK_ENDPOINT=true AWS_DEFAULT_REGION=$(cloud-init query region)
nitro-cli run-enclave --eif-path signer.eif --cpu-count 1 --memory 1024 > /dev/null; sleep 6
./enclave-key new alias/gentoo-enclave-dr key; ls -l key
nitro-cli terminate-enclave --all > /dev/null
systemctl -q enable --now enclave-signer; sleep 14; journalctl -u enclave-signer -o cat --no-pager | grep -E "^(Region|loaded|key)"' ;;
  peer)
    pcx=$(aws ec2 describe-vpc-peering-connections --region "$A" --filters Name=tag:Name,Values=$stack Name=status-code,Values=pending-acceptance,active \
      --query 'VpcPeeringConnections[0].VpcPeeringConnectionId' --output text)
    if [ "$pcx" = None ]; then
      pcx=$(aws ec2 create-vpc-peering-connection --region "$A" --vpc-id "$(output "$A" VpcId)" --peer-vpc-id "$(output "$B" VpcId)" --peer-region "$B" \
        --tag-specifications "$(tags $stack vpc-peering-connection)" --query VpcPeeringConnection.VpcPeeringConnectionId --output text)
      aws ec2 wait vpc-peering-connection-exists --region "$B" --vpc-peering-connection-ids "$pcx"; sleep 5
      aws ec2 accept-vpc-peering-connection --region "$B" --vpc-peering-connection-id "$pcx" > /dev/null
      until [ "$(aws ec2 describe-vpc-peering-connections --region "$A" --vpc-peering-connection-ids "$pcx" --query 'VpcPeeringConnections[0].Status.Code' --output text)" = active ]; do sleep 5; done
      aws ec2 create-route --region "$A" --route-table-id "$(output "$A" RouteTable)" --destination-cidr-block "${cidr[$B]}" --vpc-peering-connection-id "$pcx" > /dev/null
      aws ec2 create-route --region "$B" --route-table-id "$(output "$B" RouteTable)" --destination-cidr-block "${cidr[$A]}" --vpc-peering-connection-id "$pcx" > /dev/null
    fi
    echo "VPC peering: $pcx"
    if [ "$(cluster_peer "$B" Lifecycle)" = None ]; then
      pass=$(aws secretsmanager get-random-password --region "$A" --password-length 32 --exclude-punctuation --query RandomPassword --output text)
      for r in "$A" "$B"; do deploy "$r" gentoo-cluster-peer 13-cluster-peer.yaml "Passphrase=$pass" > /dev/null; done
      for r in "$A" "$B"; do
        [ "$r" = "$A" ] && other=$B || other=$A
        read -ra ips < <(aws fsx describe-file-systems --region "$other" --file-system-ids "$(output "$other" FileSystem)" \
          --query 'FileSystems[0].OntapConfiguration.Endpoints.Intercluster.IpAddresses' --output text)
        aws fsx create-cluster-peer --region "$r" --file-system-id "$(output "$r" FileSystem)" --peer-addresses "${ips[@]}" --allowed-svm-mode ALL \
          --passphrase-secret-arn "$(output "$r" SecretArn gentoo-cluster-peer)" --tags "$(tags $stack x | jq -c '.[0].Tags')" > /dev/null
      done
    fi
    for r in "$A" "$B"; do wait_for "cluster peer $r" cluster_peer "$r" Lifecycle; done
    [ "$(svm_peer)" != None ] || aws fsx create-storage-virtual-machine-peer --region "$B" --storage-virtual-machine-id "$(output "$B" Svm)" \
      --peer-svm-name "${svm[$A]}" --peer-cluster-name "$(cluster_peer "$B" PeerClusterName)" --applications SNAPMIRROR \
      --tags "$(tags $stack x | jq -c '.[0].Tags')" > /dev/null
    wait_for "SVM peer" svm_peer ;;
  mirror)
    [ "$(dp_volume VolumeId)" != None ] || aws fsx create-volume --region "$B" --volume-type ONTAP --name "${volume[$B]}" --tags "$(tags $stack x | jq -c '.[0].Tags')" \
      --ontap-configuration "{\"OntapVolumeType\":\"DP\",\"SizeInMegabytes\":102400,\"StorageVirtualMachineId\":\"$(output "$B" Svm)\",\"TieringPolicy\":{\"Name\":\"NONE\"}}" > /dev/null
    wait_for "DP volume" dp_volume Lifecycle
    aws fsx create-snapmirror-relationship --region "$B" --source "Path=${svm[$A]}:${volume[$A]}" --destination "VolumeId=$(dp_volume VolumeId)" \
      --transfer-schedule 5min --tags "$(tags $stack x | jq -c '.[0].Tags')" --query 'SnapmirrorRelationship.[SnapmirrorRelationshipId,Lifecycle]' --output text
    echo "The baseline transfer is running, see: fsx-dr.sh $A $B show" ;;
  show)
    mirror_state | jq -r '.records[]|"\(.state) schedule \(.transfer_schedule.name // "-") lag \(.lag_time // "-") last transfer \(.transfer.state // "-") \(.transfer.end_time // "")"'
    for r in "$A" "$B"; do      # after a failover, the server in the primary Region is off or the whole Region does not answer
      echo "== $r"; lun "$r" "" | jq -r 'to_entries[]|"\(.key): \(.value|if type=="array" then join(" ") else . end)"' || echo "No answer from ONTAP in $r"
      id=$(instance "$r" server) || id=; [ -n "$id" ] || continue
      state=$(aws ec2 describe-instances --region "$r" --instance-ids "$id" --query 'Reservations[0].Instances[0].State.Name' --output text) || continue
      [ "$state" = running ] || { echo "server $id: $state"; continue; }
      run "$r" server 'echo "$(cloud-init query availability_zone) $(cloud-init query instance_id) $(uname -r)"; findmnt -no SOURCE,FSTYPE,OPTIONS /
journalctl -b -u enclave-signer -o cat --no-pager 2>/dev/null | grep -E "^(Region|loaded|key)" || true'
    done ;;
  failover)
    aws fsx update-snapmirror-relationship --region "$B" --snapmirror-relationship-id "$(relationship SnapmirrorRelationshipId)" --state BROKEN_OFF \
      --query 'SnapmirrorRelationship.[SnapmirrorRelationshipId,Lifecycle]' --output text
    until [ "$(mirror_state | jq -r '.records[0].state')" = broken_off ]; do sleep 2; done; echo "The mirror is broken off"
    start_server "$B" ;;
  clean)
    for r in "$A" "$B"; do for n in helper server; do
      id=$(instance "$r" $n); [ -z "$id" ] || { aws ec2 terminate-instances --region "$r" --instance-ids "$id" > /dev/null; aws ec2 wait instance-terminated --region "$r" --instance-ids "$id"; echo "terminated: $id"; }
    done; done
    id=$(relationship SnapmirrorRelationshipId)
    [ "$id" = None ] || { aws fsx delete-snapmirror-relationship --region "$B" --snapmirror-relationship-id "$id" > /dev/null; gone "SnapMirror relationship" relationship SnapmirrorRelationshipId; }
    for r in "$B" "$A"; do      # the source file system has its own entry for the SVM peering
      list() { aws fsx describe-storage-virtual-machine-peers --region "$1" --query "StorageVirtualMachinePeers[?StorageVirtualMachineId=='$(output "$1" Svm)'].StorageVirtualMachinePeerId" --output text; }
      for id in $(list "$r"); do aws fsx delete-storage-virtual-machine-peer --region "$r" --storage-virtual-machine-peer-id "$id" > /dev/null; done; gone "SVM peer $r" list "$r"
    done
    for r in "$B" "$A"; do
      id=$(cluster_peer "$r" ClusterPeerId); [ "$id" = None ] || aws fsx delete-cluster-peer --region "$r" --cluster-peer-id "$id" > /dev/null; gone "cluster peer $r" cluster_peer "$r" ClusterPeerId
    done
    pcx=$(aws ec2 describe-vpc-peering-connections --region "$A" --filters Name=tag:Name,Values=$stack Name=status-code,Values=active \
      --query 'VpcPeeringConnections[0].VpcPeeringConnectionId' --output text)
    if [ "$pcx" != None ]; then
      aws ec2 delete-route --region "$A" --route-table-id "$(output "$A" RouteTable)" --destination-cidr-block "${cidr[$B]}"
      aws ec2 delete-route --region "$B" --route-table-id "$(output "$B" RouteTable)" --destination-cidr-block "${cidr[$A]}"
      aws ec2 delete-vpc-peering-connection --region "$A" --vpc-peering-connection-id "$pcx" > /dev/null
    fi
    for r in "$A" "$B"; do
      fs=$(output "$r" FileSystem)
      # without a final backup. CloudFormation would create one that is billed and has to be deleted separately
      volumes() { aws fsx describe-volumes --region "$1" --filters "Name=file-system-id,Values=$2" --query 'Volumes[?OntapConfiguration.StorageVirtualMachineRoot!=`true`].VolumeId' --output text; }
      for id in $(volumes "$r" "$fs"); do aws fsx delete-volume --region "$r" --volume-id "$id" --ontap-configuration SkipFinalBackup=true > /dev/null; done
      gone "volumes $r" volumes "$r" "$fs"
      # The stack deletes the file system only after the function, and Lambda took 20 minutes to release its network interface.
      # The file system is billed during this time, so it goes first
      svms() { aws fsx describe-storage-virtual-machines --region "$1" --filters "Name=file-system-id,Values=$2" --query 'StorageVirtualMachines[].StorageVirtualMachineId' --output text; }
      for id in $(svms "$r" "$fs"); do aws fsx delete-storage-virtual-machine --region "$r" --storage-virtual-machine-id "$id" > /dev/null; done
      gone "SVM $r" svms "$r" "$fs"
      aws fsx delete-file-system --region "$r" --file-system-id "$fs" --query Lifecycle --output text
      aws cloudformation delete-stack --region "$r" --stack-name $stack
      aws cloudformation delete-stack --region "$r" --stack-name gentoo-cluster-peer
    done
    for r in "$A" "$B"; do aws cloudformation wait stack-delete-complete --region "$r" --stack-name $stack; echo "deleted: stack $stack in $r"; done
    echo "The stacks gentoo-enclave-key-dr and their KMS keys are still there. Without the keys, nobody can open the signing key again" ;;
  *) usage ;;
esac
