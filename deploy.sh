#!/usr/bin/env bash
# Deploys the infrastructure without build servers and clients. Usage: deploy.sh infrastructure | jobs REGION TARGET ARCH | key | config TARGET | servers REGION TARGET AMI | build REGION TARGET | progress REGION TARGET | client REGION TARGET AMI | status TARGET | takeover REGION TARGET | updates REGION TARGET | agents | withdraw REGION TARGET [RELEASE] | external REGION [FAILOVER_REGION] | revoke REGION SERIAL
# Settings: settings.env, see settings.env.example
set -euo pipefail
cd "$(dirname "$0")/cloudformation"
. ../scripts/settings.sh
require CREATED_BY PURPOSE OWNER PRIMARY SECOND CLIENTS
export AWS_PAGER=""

read -ra CLIENT_REGIONS <<<"$CLIENTS"      # up to three Regions
ADMIN_ARN=${ADMIN_ARN:-}
ALARM_EMAIL=${ALARM_EMAIL:-}
EXTRA_TAG=${EXTRA_TAG:-}      # optional KEY=VALUE for all resources, for example to exclude them from an account clean up

# optional settings are only sent if they are set, so a later run without them keeps the values of the stack
optional=(); [ -z "$ADMIN_ARN" ] || optional+=("AdminPrincipalArn=$ADMIN_ARN")
tags=(); [ -z "$EXTRA_TAG" ] || tags=(--tags "$EXTRA_TAG")

deploy() { # REGION STACK TEMPLATE PARAMETERS...
  local region=$1 stack=$2 template=$3; shift 3
  echo "== $region: $stack"
  aws cloudformation deploy --region "$region" --stack-name "$stack" --template-file "$template" \
    --capabilities CAPABILITY_IAM --no-fail-on-empty-changeset ${tags[@]+"${tags[@]}"} \
    --parameter-overrides "TagCreatedBy=$CREATED_BY" "TagPurpose=$PURPOSE" "TagOwner=$OWNER" ${optional[@]+"${optional[@]}"} "$@"
}

vpc_ids() { # REGION..., prints the VPC IDs separated by commas
  local r ids=""
  for r in "$@"; do
    ids="$ids,$(aws cloudformation describe-stacks --region "$r" --stack-name gentoo-infrastructure \
      --query "Stacks[0].Outputs[?OutputKey=='VPC'].OutputValue" --output text)"
  done
  echo "${ids#,}"
}

health() { # REGION TARGET ACTION
  local out; out=$(mktemp)
  aws lambda invoke --region "$1" --function-name "gentoo-health-$2" --cli-binary-format raw-in-base64-out \
    --payload "{\"action\":\"$3\"}" "$out" >/dev/null
  cat "$out"; echo; rm -f "$out"
}

case "${1:-}" in
  infrastructure)
    build=("$PRIMARY"); [ "$SECOND" = none ] || build+=("$SECOND")
    regions=(PrimaryBuildRegion="$PRIMARY" SecondBuildRegion="$SECOND" ClientRegion1="${CLIENT_REGIONS[0]}" \
      ClientRegion2="${CLIENT_REGIONS[1]:-none}" ClientRegion3="${CLIENT_REGIONS[2]:-none}")
    [ -z "$EXTRA_TAG" ] || regions+=("ExtraTagKey=${EXTRA_TAG%%=*}" "ExtraTagValue=${EXTRA_TAG#*=}")
    # first run: VPC and bucket in every Region. An existing build Region keeps its connection.
    for r in "${build[@]}"; do deploy "$r" gentoo-infrastructure 01-build-region.yaml "${regions[@]}"; done
    for r in "${CLIENT_REGIONS[@]}"; do deploy "$r" gentoo-infrastructure 03-client-region.yaml ClientRegion="$r" ${METRIC_NAMESPACE:+"MetricNamespace=$METRIC_NAMESPACE"}; done
    # second run: replication between the Regions, build table and signing key
    b=$(vpc_ids "${build[@]}"); c=$(vpc_ids "${CLIENT_REGIONS[@]}")
    for r in "${build[@]}"; do
      deploy "$r" gentoo-infrastructure 01-build-region.yaml "${regions[@]}" ConnectRegions=yes BuildVpcIds="$b" ClientVpcIds="$c"
    done
    # third run: DynamoDB does not accept a policy in the update that creates the replicas
    deploy "$PRIMARY" gentoo-infrastructure 01-build-region.yaml "${regions[@]}" ConnectRegions=yes BuildVpcIds="$b" ClientVpcIds="$c" ProtectBuildTable=yes
    ;;
  jobs)      # once per target and build Region
    [ $# -eq 4 ] || { echo "Usage: $0 jobs REGION TARGET ARCH" >&2; exit 1; }
    # arm64 is built in the first Region, amd64 in the second one
    if [ "$4" = arm64 ] || [ "$SECOND" = none ]; then active=$PRIMARY standby=$SECOND; else active=$SECOND standby=$PRIMARY; fi
    stream=$(aws dynamodb describe-table --region "$2" --table-name gentoo-builds --query Table.LatestStreamArn --output text)
    deploy "$2" "gentoo-jobs-$3" 02-build-jobs.yaml Target="$3" Architecture="$4" ActiveRegion="$active" StandbyRegion="$standby" \
      BuildTableStreamArn="$stream" ${ALARM_EMAIL:+"AlarmEmail=$ALARM_EMAIL"} \
      ${SCHEDULE_STATE:+"ScheduleState=$SCHEDULE_STATE"} ${SCHEDULE_EXPRESSION:+"ScheduleExpression=$SCHEDULE_EXPRESSION"}
    ;;
  key)       # creates the signing key and stores it in Secrets Manager, the private part never stays on this machine
    command -v gpg-agent >/dev/null || { echo "gpg-agent is missing. In CloudShell: sudo dnf swap -y gnupg2-minimal gnupg2-full" >&2; exit 1; }
    secret=gentoo/binpkg-signing-key
    [ "$(aws secretsmanager describe-secret --region "$PRIMARY" --secret-id $secret --query 'length(keys(not_null(VersionIdsToStages,`{}`)))')" = 0 ] \
      || { echo "The secret already has a value. A new key would invalidate all packages." >&2; exit 1; }
    tmp=$(mktemp -d); trap 'gpgconf --homedir "$tmp" --kill all 2>/dev/null || true; rm -rf "$tmp"' EXIT
    export GNUPGHOME=$tmp; umask 077
    gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key "Gentoo on AWS binary packages" rsa4096 sign never
    fpr=$(gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr/{print $10; exit}')
    gpg --batch --armor --export-secret-keys "$fpr" > "$tmp/private.asc"
    aws secretsmanager put-secret-value --region "$PRIMARY" --secret-id $secret --secret-string "file://$tmp/private.asc" --query VersionId --output text
    umask 022; gpg --batch --armor --export "$fpr" > ../gentoo-client-key.asc
    echo "fingerprint: $fpr"
    echo "The public key for the clients is in gentoo-client-key.asc"
    ;;
  servers)   # launch template and Auto Scaling group, starts no server before a job is waiting
    [ $# -eq 4 ] || { echo "Usage: $0 servers REGION TARGET AMI" >&2; exit 1; }
    read -r arch device < <(aws ec2 describe-images --region "$2" --image-ids "$4" --query 'Images[0].[Architecture,RootDeviceName]' --output text)
    types=m6g.large,m7g.large,m8g.large
    if [ "$arch" = x86_64 ]; then arch=amd64 types=m6a.large,m7a.large,m6i.large,m7i.large; fi
    aws iam get-role --role-name AWSServiceRoleForEC2Spot >/dev/null 2>&1 \
      || aws iam create-service-linked-role --aws-service-name spot.amazonaws.com >/dev/null
    extra=(); [ -z "$EXTRA_TAG" ] || extra=("ExtraTagKey=${EXTRA_TAG%%=*}" "ExtraTagValue=${EXTRA_TAG#*=}")
    extra+=("AllowedInstanceTypes=${INSTANCE_TYPES:-$types}")
    extra+=("SpotMaxPrice=${SPOT_MAX_PRICE:-0.05}")
    extra+=("BurstableInstances=${BURSTABLE:-excluded}" "CpuCredits=${CPU_CREDITS:-unlimited}")
    extra+=("VCpuCount=${VCPUS:-2}" "MinMemoryMiB=${MIN_MEMORY:-8192}")
    optional=()      # this template has no admin access
    deploy "$2" "gentoo-servers-$3" 04-build-servers.yaml Target="$3" Architecture="$arch" ImageId="$4" RootDeviceName="$device" ${extra[@]+"${extra[@]}"}
    ;;
  progress)  # last steps of the running build, read through SSM
    [ $# -eq 3 ] || { echo "Usage: $0 progress REGION TARGET" >&2; exit 1; }
    id=$(aws ec2 describe-instances --region "$2" --filters "Name=tag:aws:autoscaling:groupName,Values=gentoo-build-$3" \
      Name=instance-state-name,Values=running --query 'Reservations[0].Instances[0].InstanceId' --output text)
    [ "$id" != None ] || { echo "No build server is running for $3 in $2"; exit 0; }
    cmd=$(aws ssm send-command --region "$2" --instance-ids "$id" --document-name AWS-RunShellScript --query Command.CommandId --output text \
      --parameters 'commands=["uptime; journalctl -u gentoo-build-worker --no-pager -o cat | grep -aE \"Completed|Emerging|ERROR|WARNING|failed|sign packages|upload|replication|done in\" | tail -5"]')
    sleep 8
    aws ssm get-command-invocation --region "$2" --command-id "$cmd" --instance-id "$id" --query '[Status,StandardOutputContent]' --output text
    ;;
  client)    # test client in a client Region, needs the public key from "deploy.sh key"
    [ $# -eq 4 ] || { echo "Usage: $0 client REGION TARGET AMI" >&2; exit 1; }
    key=${KEY_FILE:-../gentoo-client-key.asc}      # written by "deploy.sh key"
    [ -s "$key" ] || { echo "Public key $key not found, set KEY_FILE to its absolute path" >&2; exit 1; }
    fpr=$(gpg --batch --with-colons --show-keys "$key" 2>/dev/null | awk -F: '/^fpr/{print $10; exit}')
    read -r arch device < <(aws ec2 describe-images --region "$2" --image-ids "$4" --query 'Images[0].[Architecture,RootDeviceName]' --output text)
    if [ "$arch" = x86_64 ]; then type=t3.medium; else type=t4g.medium; fi
    extra=(); [ -z "$EXTRA_TAG" ] || extra=("ExtraTagKey=${EXTRA_TAG%%=*}" "ExtraTagValue=${EXTRA_TAG#*=}")
    optional=()      # this template has no admin access
    deploy "$2" gentoo-client 05-client.yaml Target="$3" ImageId="$4" RootDeviceName="$device" InstanceType="${CLIENT_TYPE:-$type}" Zone="${CLIENT_ZONE:-A}" \
      KeyFingerprint="$fpr" PublicKey="$(gpg --batch --dearmor < "$key" | base64 -w0)" ${extra[@]+"${extra[@]}"} \
      ${AUTO_UPDATE:+"AutoUpdate=$AUTO_UPDATE"} ${UPDATE_AFTER_HOURS:+"UpdateAfterHours=$UPDATE_AFTER_HOURS"} ${AUTO_REBOOT:+"AutoReboot=$AUTO_REBOOT"}
    ;;
  build)     # sends a build job, needs ADMIN_ARN in the jobs stack
    [ $# -eq 3 ] || { echo "Usage: $0 build REGION TARGET" >&2; exit 1; }
    url=$(aws sqs get-queue-url --region "$2" --queue-name "gentoo-build-$3" --query QueueUrl --output text)
    aws sqs send-message --region "$2" --queue-url "$url" --message-body "{\"target\":\"$3\"}" --query MessageId --output text
    ;;
  config)    # uploads config/TARGET, needs ADMIN_ARN in the infrastructure stack or a host in the VPC
    [ $# -eq 2 ] || { echo "Usage: $0 config TARGET" >&2; exit 1; }
    [ -f "../config/$2/target.conf" ] || { echo "config/$2/target.conf does not exist" >&2; exit 1; }
    account=$(aws sts get-caller-identity --query Account --output text)
    # the file "requested" is written by the build server, overlay/ is the same for all targets
    aws s3 sync --region "$PRIMARY" --delete --exclude requested --exclude 'overlay/*' --exclude 'kernel/*' --exclude portage/package.use/minimal \
      "../config/$2/" "s3://gentoo-packages-$account-$PRIMARY/config/$2/"
    case $2 in *-minimal*)      # the USE flags of the profile that the clients use, and the parts of the kernel configuration
      aws s3 cp --region "$PRIMARY" ../overlay/profiles/minimal/package.use "s3://gentoo-packages-$account-$PRIMARY/config/$2/portage/package.use/minimal"
      aws s3 sync --region "$PRIMARY" --delete ../kernel/ "s3://gentoo-packages-$account-$PRIMARY/config/$2/kernel/" ;;
    esac
    # the ebuild that compiles the CloudWatch agent needs the Manifest from "sources.sh create". A target without this package does not, for example one with the -bin packages
    lists=("../config/$2/allowed" "../config/$2/world" "../config/$2/buildonly")
    if [ -f ../overlay/app-admin/amazon-cloudwatch-agent/Manifest ] || ! grep -qsx app-admin/amazon-cloudwatch-agent "${lists[@]}"; then
      aws s3 sync --region "$PRIMARY" --delete ../overlay/ "s3://gentoo-packages-$account-$PRIMARY/config/$2/overlay/"
    else
      echo "overlay/ is not uploaded, it needs the distfiles first: bash sources.sh create" >&2
    fi
    aws s3 ls --region "$PRIMARY" --recursive "s3://gentoo-packages-$account-$PRIMARY/config/$2/"
    ;;
  status)    # what the health check sees in both build Regions
    [ $# -eq 2 ] || { echo "Usage: $0 status TARGET" >&2; exit 1; }
    health "$PRIMARY" "$2" check
    [ "$SECOND" = none ] || health "$SECOND" "$2" check
    ;;
  takeover)  # planned switch, also the way back after an outage
    [ $# -eq 3 ] || { echo "Usage: $0 takeover REGION TARGET" >&2; exit 1; }
    health "$2" "$3" takeover
    ;;
  updates)   # optional: daily check for new stable versions, once per target and build Region, needs a first release
    [ $# -eq 3 ] || { echo "Usage: $0 updates REGION TARGET" >&2; exit 1; }
    read -r arch active < <(aws cloudformation describe-stacks --region "$2" --stack-name "gentoo-jobs-$3" --output json \
      | jq -r '.Stacks[0].Parameters | map({(.ParameterKey): .ParameterValue}) | add | "\(.Architecture) \(.ActiveRegion)"')
    optional=()      # this template has no admin access
    deploy "$2" "gentoo-updates-$3" 07-update-check.yaml Target="$3" Architecture="$arch" ActiveRegion="$active" \
      ${ALARM_EMAIL:+"AlarmEmail=$ALARM_EMAIL"} ${CHECK_STATE:+"CheckState=$CHECK_STATE"} ${CHECK_EXPRESSION:+"CheckExpression=$CHECK_EXPRESSION"}
    # shows what the check would do, without a build job
    out=$(mktemp); aws lambda invoke --region "$2" --function-name "gentoo-updates-$3" --cli-binary-format raw-in-base64-out --payload '{"dryRun":true}' "$out" >/dev/null
    cat "$out"; echo; rm -f "$out"
    ;;
  agents)    # optional: daily search for new versions of both agents, once for all targets. Needs ADMIN_ARN in the infrastructure stack
    [ $# -eq 1 ] || { echo "Usage: $0 agents" >&2; exit 1; }
    account=$(aws sts get-caller-identity --query Account --output text)
    aws s3 cp --region "$PRIMARY" --only-show-errors ../scripts/agent-sources "s3://gentoo-packages-$account-$PRIMARY/agents/agent-sources"
    optional=()      # this template has no admin access
    deploy "$PRIMARY" gentoo-agents 08-agent-sources.yaml SecondBuildRegion="$SECOND" \
      ${ALARM_EMAIL:+"AlarmEmail=$ALARM_EMAIL"} ${SEARCH_STATE:+"SearchState=$SEARCH_STATE"} ${SEARCH_EXPRESSION:+"SearchExpression=$SEARCH_EXPRESSION"}
    # the first search at once, with its result
    id=$(aws codebuild start-build --region "$PRIMARY" --project-name gentoo-agent-sources --query build.id --output text)
    while sleep "${POLL:-10}"; do
      read -r status log < <(aws codebuild batch-get-builds --region "$PRIMARY" --ids "$id" --query 'builds[0].[buildStatus,logs.streamName]' --output text)
      [ "$status" = IN_PROGRESS ] || break
    done
    aws logs get-log-events --region "$PRIMARY" --log-group-name /aws/codebuild/gentoo-agent-sources --log-stream-name "$log" \
      --query 'events[].message' --output text | tr '\t' '\n' | grep -a 'agent-sources: \|^curl' || true
    echo "$status"; [ "$status" = SUCCEEDED ]
    ;;
  withdraw)  # makes the release before the current one (or RELEASE) active again, needs ADMIN_ARN in the infrastructure stack
    { [ $# -eq 3 ] || [ $# -eq 4 ]; } || { echo "Usage: $0 withdraw REGION TARGET [RELEASE]" >&2; exit 1; }
    account=$(aws sts get-caller-identity --query Account --output text)
    base="s3://gentoo-packages-$account-$2/releases/$3"; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    aws s3 cp --region "$2" --quiet "$base/CURRENT" "$tmp/CURRENT"; aws s3 cp --region "$2" --quiet "$base/HISTORY" "$tmp/HISTORY"
    current=$(cat "$tmp/CURRENT"); new=${4:-$(grep -vxF "$current" "$tmp/HISTORY" | awk -v c="$current" '$0<c{print; exit}')}
    grep -qxF -- "$new" "$tmp/HISTORY" || { echo "There is no earlier release in HISTORY${4:+ with the name $4}" >&2; exit 1; }
    aws s3 ls --region "$2" "$base/$new/build.json" >/dev/null || { echo "$new does not exist any more" >&2; exit 1; }
    # everything that is newer disappears from the list, so waiting clients do not install it either
    awk -v n="$new" '$0<=n' "$tmp/HISTORY" > "$tmp/list"; echo "$new" > "$tmp/new"
    aws s3 cp --region "$2" --quiet --cache-control max-age=60 "$tmp/list" "$base/HISTORY"
    aws s3 cp --region "$2" --quiet "$tmp/new" "$base/CURRENT"
    echo "$new is active, $current is withdrawn. Mask the faulty version in config/$3/portage/package.mask before the next build, otherwise the next release contains it again."
    ;;
  external)  # optional: CloudFront with client certificates for servers outside AWS, needs ADMIN_ARN in the infrastructure stack
    { [ $# -eq 2 ] || [ $# -eq 3 ]; } || { echo "Usage: $0 external REGION [FAILOVER_REGION]" >&2; exit 1; }
    ca=${CA_FILE:-../external-ca/ca.pem}      # written by "external-ca.sh create"
    [ -s "$ca" ] || { echo "CA certificate $ca not found, set CA_FILE to its absolute path" >&2; exit 1; }
    account=$(aws sts get-caller-identity --query Account --output text)
    bucket=gentoo-packages-$account-$2 key=external/ca-bundle.pem
    # CloudFront reads the certificate once from the bucket, a new version is uploaded only if the file has changed
    read -r etag version < <(aws s3api head-object --region "$2" --bucket "$bucket" --key $key --query '[ETag,VersionId]' --output text 2>/dev/null) || true
    if [ "${etag:-}" != "\"$(md5sum < "$ca" | cut -d' ' -f1)\"" ]; then
      version=$(aws s3api put-object --region "$2" --bucket "$bucket" --key $key --body "$ca" --content-type application/x-pem-file --query VersionId --output text)
    fi
    prefix=$(aws ec2 describe-managed-prefix-lists --region "$2" --filters "Name=prefix-list-name,Values=com.amazonaws.$2.dynamodb" \
      --query 'PrefixLists[0].PrefixListId' --output text)
    targets=$(cd ../config && ls -d */ | tr -d / | paste -sd,)
    # the function reserves 2 concurrent executions, and Lambda keeps at least 100 unreserved: new accounts can have a lower quota
    free=$(aws lambda get-account-settings --region "$2" --query AccountLimit.UnreservedConcurrentExecutions --output text 2>/dev/null) || free=0
    limit=2
    if ! [[ $free =~ ^[0-9]+$ ]] || [ "$free" -lt 102 ]; then
      limit=0; echo "Lambda has fewer than 102 unreserved concurrent executions in $2, the request function gets no limit" >&2
    fi
    optional=()      # this template has no admin access
    deploy "$2" gentoo-external 06-external-access.yaml CaBundleVersion="$version" DynamoDbPrefixList="$prefix" Targets="$targets" RequestConcurrency="$limit" \
      ${3:+"FailoverRegion=$3"} ${EXTERNAL_COUNTRIES:+"AllowedCountries=$EXTERNAL_COUNTRIES"}
    arn=$(aws cloudformation describe-stacks --region "$2" --stack-name gentoo-external \
      --query "Stacks[0].Outputs[?OutputKey=='DistributionArn'].OutputValue" --output text)
    # the replica buckets allow this distribution to read the releases
    [ -z "$ADMIN_ARN" ] || optional=("AdminPrincipalArn=$ADMIN_ARN")
    for r in "$2" ${3:+"$3"}; do deploy "$r" gentoo-infrastructure 03-client-region.yaml ClientRegion="$r" ExternalDistributionArn="$arn"; done
    aws cloudformation describe-stacks --region "$2" --stack-name gentoo-external \
      --query "Stacks[0].Outputs[?OutputKey=='Address'].[OutputKey,OutputValue]" --output text
    ;;
  revoke)    # blocks one client certificate, SERIAL as printed by "external-ca.sh sign" or "external-ca.sh serial"
    [ $# -eq 3 ] || { echo "Usage: $0 revoke REGION SERIAL" >&2; exit 1; }
    serial=$(tr -d ': ' <<<"$3" | tr 'A-F' 'a-f' | sed 's/^0*//')
    [[ $serial =~ ^[0-9a-f]+$ ]] || { echo "SERIAL has to be hexadecimal" >&2; exit 1; }
    store=$(aws cloudformation describe-stacks --region "$2" --stack-name gentoo-external \
      --query "Stacks[0].Outputs[?OutputKey=='RevocationStore'].OutputValue" --output text)
    etag=$(aws cloudfront-keyvaluestore describe-key-value-store --kvs-arn "$store" --query ETag --output text)
    aws cloudfront-keyvaluestore put-key --kvs-arn "$store" --key "$serial" --value revoked --if-match "$etag" \
      --query '[ItemCount]' --output text | sed 's/^/revoked certificates: /'
    ;;
  *) sed -n 2p "$0"; exit 1 ;;
esac
