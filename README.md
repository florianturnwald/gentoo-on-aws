# Gentoo on AWS

Compile Gentoo packages once, install them on EC2 instances in several AWS Regions.

This repository contains the CloudFormation templates and scripts for your own Gentoo build servers on AWS. A build server starts only when there is work, compiles and signs the packages, and stops again. Gentoo clients install the result as binary packages from an Amazon S3 bucket in their own Region.

![Animation: a build server compiles packages, Amazon S3 replicates them, clients install them, and the standby Region takes over after an outage](images/overview.gif)

## What it is for

Gentoo compiles packages from source. On every single instance this costs time and CPU, and the instance needs access to the Gentoo servers. This setup moves the work to one place:

- **Your own source.** After the setup, the clients get their packages and the Portage repository only from your build servers. Every client checks the signatures with your key.
- **One build for all instances.** The clients install signed binary packages and compile nothing.
- **No open ports.** All instances are in private subnets without public IPv4 addresses, inbound rules or SSH. Outbound IPv6 traffic uses an egress-only internet gateway, which accepts no connections from the internet. Access is through AWS Systems Manager.
- **Low compute costs.** One Spot Instance with 2 vCPUs runs only while packages are built.
- **A standby Region.** If the build Region sends no heartbeat for more than 30 minutes, the other one takes over.

Gentoo also offers official binary packages. Your own build servers are useful if you want your own USE flags, compiler options, package selection or signing key.

This repository is meant for people who run Gentoo on EC2 or want to try it, and as an example of how these AWS services work together. It belongs to the AWS re:Post article series "Gentoo on AWS":

1. [Building a Gentoo base AMI from the official cloud image](https://repost.aws/articles/ARJas5plOBSgG11QRUpwpIzQ/building-a-gentoo-base-ami-from-the-official-cloud-image-example-graviton-t9g-ssm-only)
2. [Building a Gentoo base AMI from scratch with chroot](https://repost.aws/articles/ARz7JcjjDrTcuX7RpqXyWKbg/building-a-gentoo-base-ami-from-scratch-with-chroot-on-amazon-linux-example-graviton-t9g-ssm-only)
3. [Gentoo build server and binhost on AWS](https://repost.aws/articles/AR2TlD57KIS-yaakIlmm4RwA/gentoo-build-server-binhost-on-aws-example-graviton-spot-two-build-regions-ssm-only)

## How it works

A client can request a package. The request travels through the DynamoDB global table, so client and build server never connect to each other:

![Animation: the ten steps from the request of a client to the installed package](images/package-request.gif)

The complete architecture:

![Architecture: a build Region with VPC, Auto Scaling group, endpoints, queue and bucket, a client Region with replica bucket and clients, and a DynamoDB global table](images/architecture.png)

The Regions in the pictures and examples are the ones of my test. You choose your own.

## Contents

| Path | Purpose |
| --- | --- |
| `cloudformation/01-build-region.yaml` | VPC, endpoints, package bucket, build table and signing key secret |
| `cloudformation/02-build-jobs.yaml` | Queue, schedule, client requests, health check and IAM role, once per build target |
| `cloudformation/03-client-region.yaml` | VPC, endpoints, replica bucket and instance profile |
| `cloudformation/04-build-servers.yaml` | Launch template and Auto Scaling group of the build servers, once per build target |
| `cloudformation/05-client.yaml` | Test client in a client Region |
| `config/arm64-base/` | Portage configuration and package lists of the build target for Arm |
| `config/amd64-base/` | The same for x86 |
| `overlay/` | Ebuilds for packages that are not in the Gentoo repository, at the moment the Amazon CloudWatch agent |
| `scripts/gentoo-build-worker` | Builds, signs and publishes the packages on the build server |
| `scripts/gentoo-client-sync` | Binds a client to the packages of the build servers |
| `scripts/prepare-ami` | Installs the AWS CLI and both scripts on the instance that becomes the AMI |
| `scripts/first-boot` | Prepares the official image without SSH: SSM Agent, DHCP client, kernel package |
| `settings.env.example` | Your tags, Regions and options, copy it to `settings.env` |
| `deploy.sh` | Deploys the templates in the right order |
| `ami.sh` | Builds the AMI of the build servers and clients |
| `official-image.sh` | Registers the official Gentoo cloud image as an AMI, if you have no base AMI yet |
| `sources.sh` | Creates the source archives for the packages in `overlay/` |

## Before you start

- **Permissions** for CloudFormation, IAM and the services in the picture. The scripts were tested in AWS CloudShell only. They need a Linux system with Bash, GNU coreutils and tar, curl, the AWS CLI v2, `jq` and GnuPG. `official-image.sh` also needs `qemu-img` and Python 3 with boto3, `sources.sh` needs Go.
- **Regions:** up to two for building and one to three for clients, all different. The templates offer the 17 commercial Regions that are enabled by default. Decide on them first: the scripts do not cover adding or removing a Region later.
- **Spot quota:** *All Standard (A, C, D, H, I, M, R, T, Z) Spot Instance Requests* has to allow at least 2 vCPUs in the build Regions.
- **Spot price:** a build server starts only below 0.05 USD per hour. In some Regions this is not enough. On December 23, 2026, the lowest price of the three Arm types was 0.0507 USD in ap-southeast-1 and 0.0499 USD in eu-central-1. Check the price and set `SPOT_MAX_PRICE` before you run `deploy.sh servers`.
- **Names:** the stacks, exports, the table `gentoo-builds` and the secret `gentoo/binpkg-signing-key` have fixed names, so the setup can exist once per AWS account.

The AMI is built on a temporary instance. It needs an instance profile with the managed policy `AmazonSSMManagedInstanceCore`. If you have none:

```bash
aws iam create-role --role-name gentoo-ami-build --assume-role-policy-document \
  '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
aws iam attach-role-policy --role-name gentoo-ami-build --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
aws iam create-instance-profile --instance-profile-name gentoo-ami-build
aws iam add-role-to-instance-profile --instance-profile-name gentoo-ami-build --role-name gentoo-ami-build
```

## 1. Settings

```bash
git clone https://github.com/florianturnwald/gentoo-on-aws.git
cd gentoo-on-aws
cp settings.env.example settings.env     # enter your tags, Regions and instance profile
```

`settings.env` is ignored by Git, so your values are never committed. The scripts stop if a required value is missing.

The buckets, the queue and the build table deny data access from outside the VPCs, also for administrators. To upload the configuration and to start builds from CloudShell, enter your own role as `ADMIN_ARN`. This prints its ARN, also for roles of IAM Identity Center:

```bash
aws iam get-role --role-name "$(aws sts get-caller-identity --query Arn --output text | cut -d/ -f2)" --query Role.Arn --output text
```

This role can then read and change the buckets, the queue and the build table. The signing key has no such exception: it can only be read from inside the build VPCs.

## 2. Infrastructure, key and configuration

```bash
bash deploy.sh infrastructure                       # all Regions: VPC, endpoints, buckets, build table
bash deploy.sh jobs us-west-2 arm64-base arm64      # queue, health check and role, in every build Region
bash deploy.sh jobs eu-north-1 arm64-base arm64

sudo dnf swap -y gnupg2-minimal gnupg2-full         # only in CloudShell: its GnuPG has no gpg-agent
bash deploy.sh key                                  # creates the signing key once and stores it in Secrets Manager
bash deploy.sh config arm64-base                    # uploads config/arm64-base to the package bucket
```

The weekly build is deployed in the disabled state. To enable it, set `SCHEDULE_STATE=ENABLED` in `settings.env` and run `deploy.sh jobs` again.

The templates can also be deployed without the scripts, for example in the CloudFormation console. Tags and Regions have no default there: enter the tags and select the Regions from the lists. The descriptions of the parameters name the order of the runs.

## 3. AMI

The build servers and clients use one AMI. It is based on the AMI of one of the two articles and is built in the private VPC, so the infrastructure has to be deployed first.

```bash
bash ami.sh launch ami-0123456789abcdef0   # your base AMI
bash ami.sh prepare    # installs the AWS CLI and the scripts, then stops the instance
bash ami.sh status     # repeat until it shows Success
bash ami.sh image      # creates the AMI
bash ami.sh cleanup    # terminates the instance
```

Without a base AMI you can start from the official cloud image, for Arm or x86. It is prepared at its first boot in the private subnet, without a key pair:

```bash
sudo dnf install -y qemu-img                           # in CloudShell
bash official-image.sh arm64                           # writes the image into a snapshot and registers it, prints the AMI ID
bash ami.sh launch ami-0123456789abcdef0 official      # then prepare, status, image and cleanup as above
```

While the AMI is built, packages still come from the Gentoo servers, because there is no build server yet: the AWS CLI in `ami.sh prepare`, and for the official image also the DHCP client and the kernel package.

## 4. Build servers

```bash
bash ami.sh copy ami-0123456789abcdef0 eu-north-1                      # AMI for the standby Region
bash deploy.sh servers us-west-2 arm64-base ami-0123456789abcdef0      # starts no instance yet
bash deploy.sh servers eu-north-1 arm64-base ami-0fedcba9876543210
bash deploy.sh build us-west-2 arm64-base                              # first build
bash deploy.sh progress us-west-2 arm64-base                           # last steps of the running build
```

A waiting job starts one M6g, M7g or M8g Spot Instance of size `large` (2 vCPUs, 8 GiB) for at most 0.05 USD per hour. The first build of 437 packages took 225 minutes on an `m8g.large`, later builds reuse the packages. The server is terminated 15 minutes after the last job. Change it with `INSTANCE_TYPES`, `VCPUS`, `MIN_MEMORY` and `SPOT_MAX_PRICE`.

T4g is not the default because compiling is a constant load: in unlimited mode the surplus CPU credits are billed in addition to the Spot price, in standard mode the server is slowed down to its baseline. To use it anyway, set `INSTANCE_TYPES=t4g.large BURSTABLE=required` and optionally `CPU_CREDITS=standard`. For the clients T4g is a good choice, they do not compile.

Health check and takeover:

```bash
bash deploy.sh status arm64-base               # owner and heartbeat in both build Regions
bash deploy.sh takeover us-west-2 arm64-base   # switch the active build Region, also the way back after an outage
```

## 5. Client

```bash
bash ami.sh copy ami-0123456789abcdef0 eu-west-1
bash deploy.sh client eu-west-1 arm64-base ami-0a1b2c3d4e5f67890      # CLIENT_TYPE=t9g.medium where T9g is available
```

If the instance type does not exist in the first Availability Zone of your account, set `CLIENT_ZONE=B`. Then run this on the client in Session Manager:

```bash
sudo gentoo-client-sync          # current release: repository snapshot and package source
sudo emerge -avuDN @world        # installs signed packages without compiling
```

The packages in `config/TARGET/allowed` can be requested from a client:

```bash
aws dynamodb put-item --region eu-west-1 --table-name gentoo-builds --item \
  '{"target":{"S":"request#arm64-base"},"item":{"S":"'$(date -u +%Y%m%dT%H%M%SZ)'-htop"},"package":{"S":"sys-process/htop"}}'
```

## Your own packages: Amazon CloudWatch agent

The agent is not in the Gentoo repository. `overlay/` contains an ebuild that compiles it from the source on the build server. The build servers reach the internet only over IPv6, and github.com has no IPv6 address. Portage also builds without network access. So the source and its Go modules are stored in the package buckets first:

```bash
sudo dnf install -y golang
bash sources.sh create                # downloads the source and the Go modules, writes the Manifest
bash sources.sh upload                # to the package buckets of the build Regions
bash deploy.sh config arm64-base      # uploads config/arm64-base and overlay/
```

After that, a client can request `app-admin/amazon-cloudwatch-agent`. For a new version of the agent, rename the ebuild and repeat these steps. I built version 1.300076.0 only, so a newer version may need changes in the ebuild. The build server signs `overlay/` together with each release, and `gentoo-client-sync` installs it as the repository `own`.

The clients may only send metrics and logs if `METRIC_NAMESPACE` is set in `settings.env` when you run `deploy.sh infrastructure`. Metrics are limited to this namespace, logs to the group `/gentoo/clients`. Both are billed by CloudWatch. After the package is installed, start the agent on the client:

```bash
sudo amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -s -c file:/opt/aws/amazon-cloudwatch-agent/doc/example-ipv6.json
```

The example uses the namespace `Gentoo/Clients` and the dual-stack endpoints, because the clients reach the internet only over IPv6. In my tests the build server needed 29 minutes on Arm and 36 minutes on x86 for the release that added the agent. The clients installed it in 10 and 14 seconds.

## x86

A release needs a build server of the same architecture, the worker stops otherwise. `config/amd64-base/` is the target for x86. With two build Regions, `deploy.sh jobs` makes the second one the active Region for x86:

```bash
bash deploy.sh jobs eu-north-1 amd64-base amd64
bash deploy.sh jobs us-west-2 amd64-base amd64
bash deploy.sh config amd64-base

export PRIMARY=eu-north-1            # official-image.sh and ami.sh work in this Region
bash official-image.sh amd64
bash ami.sh launch ami-0123456789abcdef0 official      # then prepare, status, image and cleanup
bash ami.sh copy ami-0fedcba9876543210 us-west-2       # standby for x86
unset PRIMARY

bash deploy.sh servers eu-north-1 amd64-base ami-0fedcba9876543210
bash deploy.sh servers us-west-2 amd64-base ami-0a9b8c7d6e5f43210
bash deploy.sh build eu-north-1 amd64-base
```

My first x86 release took 254 minutes on a `large` instance. A first attempt had been stopped by a real Spot interruption after 32 minutes. An x86 client on a `t3.medium` then updated its 320 packages in 19 minutes without compiling.

Emulation with QEMU is not an option for complete releases. In my test on a `t4g.large`, x86 emulation made the `configure` script of bash 50 times slower and compiling single C files 120 to 161 times slower. Amazon SQS keeps a job reserved for at most 12 hours.

## Costs

The interface endpoints are billed per hour, also without a running build server: about 30 USD per month and build Region with one Availability Zone. A setup without a standby Region (`SECOND=none`) halves this. Compute, storage, data transfer between Regions, DynamoDB and the optional CloudWatch data are billed in addition.

## Clean up

Delete the stacks in this order. Wait until one is gone before you delete the next one, because they use values of each other:

```bash
aws cloudformation delete-stack --region eu-west-1 --stack-name gentoo-client                     # in every client Region
aws cloudformation delete-stack --region us-west-2 --stack-name gentoo-servers-arm64-base         # in every build Region
aws cloudformation delete-stack --region us-west-2 --stack-name gentoo-jobs-arm64-base            # in every build Region
aws cloudformation delete-stack --region us-west-2 --stack-name gentoo-infrastructure             # in all Regions
```

The templates keep the buckets, the table `gentoo-builds` and the secret, so that no packages or keys are lost by accident. Delete them separately, together with the AMIs and their snapshots.

## Security

- Never commit the private signing key. `deploy.sh key` stores it in AWS Secrets Manager only and removes the local copy.
- Whoever can run commands on a build server can sign packages. Restrict the access to Session Manager and Run Command for these instances.
- Stage3 archives and cloud images are verified with the Gentoo release key, packages and repository snapshots with your own key. The SSM Agent for the official image and the source archive of the CloudWatch agent are downloaded over HTTPS without a signature check.

## Tested

- Complete setup with two build Regions (us-west-2, eu-north-1) and three client Regions (us-east-1, eu-west-1, ap-south-1), Arm and x86, including takeover and Spot interruptions.
- Fresh installation of this repository in other Regions (eu-west-3, eu-west-2) without a standby Region, from the deployment to the start of the first build.
- For all 17 Regions in the templates: the services, endpoints and instance types exist (checked on December 23, 2026). A build was not run in every Region.

All tests ran in one AWS account. Organization policies, quotas or a customer managed KMS key for EBS encryption by default can require changes in yours.

## Author

Florian Turnwald, [AWS re:Post](https://repost.aws/community/users/USJXkr3qR9RjaO9IxEUVynGg), [LinkedIn](https://www.linkedin.com/in/florian-turnwald-1080945b)

## License

[MIT-0](LICENSE): use, change and share it as you like, no attribution required. Provided without warranty. This is not an official project of AWS or the Gentoo Foundation.
