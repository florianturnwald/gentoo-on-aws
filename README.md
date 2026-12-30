# Gentoo on AWS

Compile Gentoo packages once, install them on EC2 instances in several AWS Regions.

This repository contains the CloudFormation templates and scripts for your own Gentoo build servers on AWS. A build server starts only when there is work, compiles and signs the packages, and stops again. Gentoo clients install the result as binary packages from an S3 bucket in their own Region.

![Animation: a build server compiles packages, S3 replicates them, clients install them, and the standby Region takes over after an outage](images/overview.gif)

## What it is for

Gentoo compiles packages from source. On every single instance this costs time and CPU, and the instance needs access to the Gentoo servers. This setup moves the work to one place:

- **Your own source.** After the setup, the clients get their packages and the Gentoo ebuild repository only from your build servers. Every client checks the signatures with your key.
- **One build for all instances.** The clients install signed binary packages and compile nothing.
- **No open ports.** All instances are in private subnets without public IPv4 addresses, inbound rules or SSH. Outbound IPv6 traffic uses an egress-only internet gateway, which accepts no connections from the internet. Access is through SSM Session Manager.
- **Low compute costs.** One Spot Instance with 2 vCPUs runs only while packages are built.
- **A standby Region.** If the build Region sends no heartbeat for more than 30 minutes, the other one takes over.

Gentoo also offers official binary packages. Your own build servers are useful if you want your own USE flags, `CFLAGS`, package selection or signing key.

Two parts need no build server: the [root file system of an instance on FSx for NetApp ONTAP](#fsx-root) uses only the VPC and a Gentoo AMI, and its [disaster recovery in another Region](#fsx-dr) brings its own VPCs.

This repository is meant for people who run Gentoo on EC2 or want to try it, and as an example of how these AWS services work together. It belongs to the AWS re:Post article series "Gentoo on AWS":

1. [Building a Gentoo base AMI from the official cloud image](https://repost.aws/articles/ARJas5plOBSgG11QRUpwpIzQ/building-a-gentoo-base-ami-from-the-official-cloud-image-example-graviton-t9g-ssm-only)
2. [Building a Gentoo base AMI from scratch with chroot](https://repost.aws/articles/ARz7JcjjDrTcuX7RpqXyWKbg/building-a-gentoo-base-ami-from-scratch-with-chroot-on-amazon-linux-example-graviton-t9g-ssm-only)
3. [Gentoo build server and binhost on AWS](https://repost.aws/articles/AR2TlD57KIS-yaakIlmm4RwA/gentoo-build-server-binhost-on-aws-example-graviton-spot-two-build-regions-ssm-only)
4. [Adding an amd64 target](https://repost.aws/articles/ARApvbBCgbTou1pQl9MmEAmQ/gentoo-build-server-binhost-on-aws-adding-an-amd64-target-example-spot-standby-region-ssm-only)
5. [Your own ebuilds, with the CloudWatch agent as the example](https://repost.aws/articles/ARHIgVwzgdRlG5XM-qKsQExA/your-own-ebuilds-on-the-gentoo-build-server-on-aws-example-cloudwatch-agent-arm64-and-amd64-ipv6-only)
6. [Servers outside AWS with CloudFront and client certificates](https://repost.aws/articles/ARRXdU-eHFTFO4SSA_Gbh6sA/gentoo-build-server-binhost-on-aws-access-for-on-premises-clients-example-cloudfront-client-certificates-package-requests)
7. [A minimal image with your own kernel](https://repost.aws/articles/ARmiuWuj2bSN-Ilw1vRw0lxQ/a-minimal-gentoo-image-for-ec2-with-your-own-kernel-example-t9g-t8i-and-t3a-no-initramfs-ssm-only)
8. [Gentoo Hardened](https://repost.aws/articles/AR5ulSuKopTiu0W9PmZPyutw/gentoo-hardened-on-ec2-example-t9g-t8i-and-t3a-kernel-with-lockdown-and-without-modules-ssm-only)
9. [Automatic updates from your own build server](https://repost.aws/articles/ARU_Z6KrNpTu-YlZBFzT_2Hg/keeping-gentoo-on-ec2-up-to-date-automatic-updates-from-your-own-build-server-example-eventbridge-scheduler-lambda-systemd-timer)
10. [New versions of the SSM Agent and the CloudWatch agent](https://repost.aws/articles/ARYycJjL_bQKuzVfl4eOiYKA/keeping-the-ssm-agent-and-the-cloudwatch-agent-current-on-gentoo-example-own-ebuilds-packages-signed-by-aws-state-manager)
11. [The signing key in a Nitro Enclave](https://repost.aws/articles/ARdwEIYznMT_e23cqMXJmIVA/signing-gentoo-packages-in-a-nitro-enclave-example-graviton-kms-attestation-gpkg-sign)
12. [Booting over iSCSI with the root volume on FSxN](https://repost.aws/articles/AR5ZU5C-vlTESsxD-FEJt-VQ/booting-gentoo-on-ec2-over-iscsi-with-the-root-volume-on-fsxn-example-graviton-t9g-ipxe-on-a-1-gib-ebs-volume-failover-to-another-az)
13. [Cross-Region DR with SnapMirror, Nitro Enclave and a multi-Region KMS key](https://repost.aws/articles/ARmTLEVLxgQryZ1XHF_Pjgyw/cross-region-dr-for-gentoo-on-ec2-example-iscsi-root-volume-on-fsxn-snapmirror-nitro-enclave-kms-multi-region-key)

The re:Post Selection [Gentoo on AWS](https://repost.aws/selections/KPc9iTlkKGS3CSWLFDylrl2g/gentoo-on-aws-base-ami-build-server-signed-binary-packages-amd64-your-own-ebuilds-and-servers-outside-aws) lists the articles together with the documentation behind them.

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
| `cloudformation/06-external-access.yaml` | Optional: CloudFront with client certificates for servers outside AWS |
| `cloudformation/07-update-check.yaml` | Optional: daily check for new stable versions, once per build target |
| `cloudformation/08-agent-sources.yaml` | Optional: daily search for [new versions of both agents](#agents), once for all targets |
| `cloudformation/09-enclave-key.yaml` | Optional: KMS key for the [signing key in a Nitro Enclave](#enclave) |
| `cloudformation/10-fsx-root.yaml` | Optional: Multi-AZ file system, subnets and helper instance for the [root file system on FSx for ONTAP](#fsx-root) |
| `cloudformation/11-fsx-dr.yaml` | Optional: VPC and Single-AZ file system for the [disaster recovery in another Region](#fsx-dr), once per Region |
| `cloudformation/12-enclave-key-dr.yaml` | Optional: multi-Region KMS key for the signing key, primary key or replica |
| `cloudformation/13-cluster-peer.yaml` | Optional: passphrase for the cluster peering of the two file systems |
| `cloudformation/test-external-server.yaml` | Test server for `06`: own VPC, no inbound rule, outbound HTTPS only |
| `config/arm64-base/` | Portage configuration and package lists of the build target for arm64 |
| `config/amd64-base/` | The same for amd64, as Gentoo calls 64-bit x86 |
| `config/*-minimal/`, `config/*-minimal-hardened/` | Optional: targets for a [minimal and a hardened image](#minimal) |
| `kernel/` | Kernel configuration of these images, with the reason for each part, and the script that puts it together |
| `overlay/` | Ebuilds that are not in the Gentoo ebuild repository: CloudWatch agent, SSM Agent (compiled or from the packages of AWS), Nitro CLI and the settings of the minimal images |
| `scripts/gentoo-build-worker` | Builds, signs and publishes the packages on the build server |
| `scripts/gentoo-client-sync` | Binds a client to the packages of the build servers |
| `scripts/gentoo-client-update` | Optional: installs new releases on a client once a day |
| `scripts/gentoo-request` | Requests a package from a server outside AWS |
| `scripts/prepare-ami` | Installs the AWS CLI and the scripts on the instance that becomes the AMI |
| `scripts/minimal-image` | Installs a minimal image on an empty volume |
| `scripts/agent-sources` | Collects the source of new agent versions, runs in CodeBuild |
| `scripts/first-boot` | Prepares the official image without SSH: SSM Agent, DHCP client, kernel package |
| `enclave/` | Optional: builds the image of the enclave, loads the signing key and connects it with GnuPG |
| `fsx-root/` | Optional: prepares the helper instance, copies Gentoo to the LUN and maps the LUN to one instance |
| `settings.env.example` | Your tags, Regions and options, copy it to `settings.env` |
| `deploy.sh` | Deploys the templates in the right order |
| `ami.sh` | Builds the AMI of the build servers and clients |
| `fsx-root.sh` | Starts and moves instances with the root file system on FSx for ONTAP |
| `fsx-dr.sh` | Replicates the root LUN to another Region with SnapMirror and starts the server there |
| `minimal-ami.sh` | Builds an AMI from the packages of a minimal target |
| `official-image.sh` | Registers the official Gentoo cloud image as an AMI, if you have no base AMI yet |
| `sources.sh` | Creates the distfiles for the packages in `overlay/` |
| `external-ca.sh` | Certificate authority for the client certificates of servers outside AWS |

## Before you start

- **Permissions** for CloudFormation, IAM and the services in the picture. The scripts were tested in CloudShell only. They need a Linux system with Bash, GNU coreutils and tar, curl, the AWS CLI v2, `jq` and GnuPG. `official-image.sh` also needs `qemu-img` and Python 3 with boto3, `sources.sh` needs Go.
- **Regions:** up to two for building and one to three for clients, all different. The templates offer the 17 commercial Regions that are enabled by default. Decide on them first: the scripts do not cover adding or removing a Region later.
- **Account plan:** the instance types that the scripts use are not on the list of types for AWS accounts on the Free plan. I have not tested the setup in such an account.
- **Instance types:** all default types are built on the AWS Nitro System. The amd64 AMI boots with UEFI, so older types without UEFI support, such as T2, do not work.
- **Spot quota:** *All Standard (A, C, D, H, I, M, R, T, Z) Spot Instance Requests* has to allow at least 2 vCPUs in the build Regions.
- **Spot price:** a build server starts only below 0.05 USD per hour. In some Regions this is not enough. On Dec 23, 2026, the lowest price of the three Graviton types was 0.0507 USD in ap-southeast-1 and 0.0499 USD in eu-central-1. Check the price and set `SPOT_MAX_PRICE` before you run `deploy.sh servers`.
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

Without a base AMI you can start from the official cloud image, for arm64 or amd64. It is prepared at its first boot in the private subnet, without a key pair:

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

A waiting job starts one M6g, M7g or M8g Spot Instance of size `large` (2 vCPUs, 8 GiB) for at most 0.05 USD per hour. The first build of 437 packages took 225 minutes on an `m8g.large`, later builds reuse the packages. `MAKEOPTS="-j2"` in `make.conf` uses both vCPUs. The default of Portage also limits the load, and ninja then started only one job on such a server. The server is terminated 15 minutes after the last job. Change it with `INSTANCE_TYPES`, `VCPUS`, `MIN_MEMORY` and `SPOT_MAX_PRICE`.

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
sudo gentoo-client-sync          # current release: repository snapshot and binrepos.conf
sudo emerge -avuDN @world        # installs signed packages without compiling
```

The packages in `config/TARGET/allowed` can be requested from a client:

```bash
aws dynamodb put-item --region eu-west-1 --table-name gentoo-builds --item \
  '{"target":{"S":"request#arm64-base"},"item":{"S":"'$(date -u +%Y%m%dT%H%M%SZ)'-htop"},"package":{"S":"sys-process/htop"}}'
```

<a id="updates"></a>

## Automatic updates

Gentoo is a rolling release: a server that installs the updates regularly stays current, security fixes included, and never has to move to a next major version. This part does it without manual steps. It is optional. Without it, the build servers build once a week if you set `SCHEDULE_STATE=ENABLED`, and you start the update on every client yourself.

**Build servers.** Deploy the check in both build Regions, after the first release:

```bash
bash deploy.sh updates us-west-2 arm64-base      # shows at once what the check finds, without a build
bash deploy.sh updates eu-north-1 arm64-base
```

Once a day, a Lambda function in the build VPC reads the [feed of the stable versions](https://packages.gentoo.org/arches/arm64/stable) for your architecture and compares it with the packages of the current release. It sends a build job only if one of them has a new version, kernels included. It ignores versions that are older than those in the release, for example 6.12.122 if your release has 6.18.68. The feed is only a hint: the build server decides with Portage and your configuration what it builds. Keep the weekly build enabled as well. It also finds what the feed does not list, such as your own ebuilds.

A build without a new package creates no release. If `KEEP_RELEASES` is set in `target.conf`, the build server removes the oldest releases as soon as the list is full. The buckets keep deleted files for 30 more days.

**Clients.** The timer runs once a day between 06:00 and 08:00 UTC:

```bash
sudo gentoo-client-update enable       # or AUTO_UPDATE=yes for "deploy.sh client"
sudo gentoo-client-update              # one update now
sudo gentoo-client-update reboot       # the same, with a restart if it is necessary
journalctl -u gentoo-client-update     # results
```

The script needs nothing from EC2, so a server outside AWS can use it in the same way. Copy it to `/usr/local/sbin` there. Settings in `/etc/gentoo-client.conf`:

| Setting | Meaning |
| --- | --- |
| `UPDATE_AFTER_HOURS=24` | Installs a release only when it is at least one day old. Use 0 (default) on one test client and 24 on the others, so you see a problem first on the test client |
| `AUTO_REBOOT=yes` | Restarts the system if the kernel, glibc or systemd was replaced or if a service still uses replaced files. By default, the script only reports this |
| `DEPCLEAN=yes` | Removes packages that `@world` does not need with `emerge --depclean`, except the kernels. Portage leaves such packages out of updates, for example the build tools of the base AMI. By default, the script only reports how many there are. Look at `emerge --pretend --depclean` first and add what you want to keep with `emerge --noreplace` |

The script first runs `emerge --pretend` and stops before the first change if Portage cannot resolve the update with the packages of the release. It does not merge configuration files, so `dispatch-conf` is still your task. Of the kernel packages, it keeps the version of the release and the one that is running. It removes the others with their initramfs, modules and boot entries.

**Security fixes** reach the clients as new versions, like every other update. `glsa-check --test all` compares a client with the Gentoo security advisories. They are part of every release, so it works without access to the Gentoo servers. A client that waits because of `UPDATE_AFTER_HOURS` gets an urgent fix at once with `sudo gentoo-client-sync && sudo emerge -uDN @world`.

**Back to the release before:**

```bash
bash deploy.sh withdraw us-west-2 arm64-base
```

Clients that wait do not install the withdrawn release. It stays in the bucket until you delete it. Clients that already have it go back with their next update, as far as Portage allows it: glibc, for example, refuses an older version. If the kernel is affected, the client needs a restart, with `AUTO_REBOOT=yes` or `gentoo-client-update reboot`. Mask the faulty version in `config/TARGET/portage/package.mask` before the next build, otherwise the next release contains it again.

**SSM Agent and `AWS-UpdateSSMAgent`.** If you use Quick Setup or the automatic agent update of Fleet Manager, Systems Manager runs this document every two weeks on your instances. Gentoo is not among the operating systems that it supports. As soon as there is a newer agent, the document stops the running one and then fails, because its package for Linux needs `rpm`. The agent stays stopped, and Session Manager is the only access to the instance. The AMI from `ami.sh prepare` and the package from `overlay/` therefore set `UpheldBy=multi-user.target` for the agent, so systemd starts it again after every stop. The document still ends with `Failed`. For an instance from an older AMI:

```bash
sudo mkdir -p /etc/systemd/system/amazon-ssm-agent.service.d
printf '[Install]\nUpheldBy=multi-user.target\n' | sudo tee /etc/systemd/system/amazon-ssm-agent.service.d/upheld.conf
sudo systemctl enable amazon-ssm-agent
```

In the minimal images, the SSM Agent is a package from `overlay/`. The base AMI has the version that was current when it was built, installed from the package of AWS. To get updates there too, request the package once, as shown in section 5, and install it when it is part of a release:

```bash
sudo gentoo-client-sync && sudo emerge app-admin/amazon-ssm-agent      # replaces the files, the settings stay
sudo systemctl restart amazon-ssm-agent                                # Session Manager connects again after a few seconds
```

<a id="agents"></a>

### New versions of the SSM Agent and the CloudWatch agent

The feed of Gentoo does not list these two packages. This optional part looks for new versions once a day and brings them to the clients in the same way as all other updates:

```bash
bash deploy.sh infrastructure                    # once, the package buckets have to let the search in
bash deploy.sh jobs us-west-2 arm64-base arm64   # and updates, for every target and build Region
bash deploy.sh updates us-west-2 arm64-base
bash deploy.sh agents                            # deploys the search and runs it for the first time
```

1. At 03:30 UTC, a CodeBuild project reads the version files that AWS publishes in the S3 buckets of the Region. For a new version, it downloads the source from GitHub, for the CloudWatch agent also the Go modules, and stores the archives with their checksums in the package buckets. It runs outside of the VPC, because github.com has no IPv6 address. It can write archives and checksums only, no ebuilds and no configuration.
2. The daily check compares the versions with the current release and sends a build job if the target contains the agent.
3. The build server copies your ebuild in `overlay/` to the new version, compiles and signs it. If it cannot be built, the release gets all other updates and keeps the version before. The check then fails once for this version, so its alarm sends a mail.
4. `gentoo-client-update` installs the package and restarts the two agents only, not the system.

AWS does not sign the source on GitHub. The checksums protect the archives from the first download on. Use a test client and `UPDATE_AFTER_HOURS=24` for the others.

Without this part, rename the ebuild for a new version, and run `sources.sh create`, `sources.sh upload` and `deploy.sh config TARGET`.

### The packages of AWS

If you prefer the binaries that AWS builds and signs, `overlay/` also contains `app-admin/amazon-ssm-agent-bin` and `app-admin/amazon-cloudwatch-agent-bin`. They install the `.deb` packages from the S3 buckets of AWS. Before unpacking, the build server verifies the signature with the public key of AWS in `files/`. No distfiles of your own are needed. The CloudWatch agent then includes the JMX metrics too.

Replace the names in `config/TARGET/allowed` or, for a minimal target, in `config/TARGET/world` and `scripts/minimal-image`. A target without the compiled CloudWatch agent does not need `sources.sh create` before `deploy.sh config`. A client that already has the other package changes with:

```bash
sudo emerge --deselect app-admin/amazon-ssm-agent && sudo emerge app-admin/amazon-ssm-agent-bin
```

The daily search does not update these two. For a new version, rename the ebuild and create the Manifest with `ebuild FILE.ebuild manifest` on a Gentoo system that reaches the internet. The path of the CloudWatch agent contains a build number, `MY_PV` in the ebuild. The current one is in [`CWAGENT_VERSION`](https://amazoncloudwatch-agent-us-east-1.s3.us-east-1.amazonaws.com/info/latest/CWAGENT_VERSION). The signing key of the SSM Agent [is valid until 25 November 2027](https://docs.aws.amazon.com/systems-manager/latest/userguide/verify-agent-signature.html).

<a id="your-own-packages-amazon-cloudwatch-agent"></a>

## Your own packages: CloudWatch agent

The agent is not in the Gentoo ebuild repository. `overlay/` contains an ebuild that compiles it from the source on the build server. The build servers reach the internet only over IPv6, and github.com has no IPv6 address. Portage also builds without network access. So the source and its Go modules are stored as distfiles in the package buckets first:

```bash
sudo dnf install -y golang
bash sources.sh create                # downloads the sources and the Go modules, writes the Manifest
bash sources.sh upload                # to the package buckets of the build Regions
bash deploy.sh config arm64-base      # uploads config/arm64-base and overlay/
```

After that, a client can request `app-admin/amazon-cloudwatch-agent`. For a new version of the agent, rename the ebuild and repeat these steps. I built version 1.300076.0 only, so a newer version may need changes in the ebuild. The build server signs `overlay/` together with each release, and `gentoo-client-sync` installs it as the repository `own`.

The clients may only send metrics and logs if `METRIC_NAMESPACE` is set in `settings.env` when you run `deploy.sh infrastructure`. Metrics are limited to this namespace, logs to the group `/gentoo/clients`. Both are billed by CloudWatch. After the package is installed, start the agent on the client:

```bash
sudo amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -s -c file:/opt/aws/amazon-cloudwatch-agent/doc/example-ipv6.json
```

The example uses the namespace `Gentoo/Clients` and the dual-stack endpoints, because the clients reach the internet only over IPv6. In my tests the build server needed 29 minutes on arm64 and 36 minutes on amd64 for the release that added the agent. The clients installed it in 10 and 14 seconds.

<a id="x86"></a>

## amd64

A release needs a build server of the same architecture, the worker stops otherwise. `config/amd64-base/` is the target for amd64 (64-bit x86). With two build Regions, `deploy.sh jobs` makes the second one the active Region for this target:

```bash
bash deploy.sh jobs eu-north-1 amd64-base amd64
bash deploy.sh jobs us-west-2 amd64-base amd64
bash deploy.sh config amd64-base

export PRIMARY=eu-north-1            # official-image.sh and ami.sh work in this Region
bash official-image.sh amd64
bash ami.sh launch ami-0123456789abcdef0 official      # then prepare, status, image and cleanup
bash ami.sh copy ami-0fedcba9876543210 us-west-2       # standby for amd64
unset PRIMARY

bash deploy.sh servers eu-north-1 amd64-base ami-0fedcba9876543210
bash deploy.sh servers us-west-2 amd64-base ami-0a9b8c7d6e5f43210
bash deploy.sh build eu-north-1 amd64-base
```

My first amd64 release took 254 minutes on a `large` instance. A first attempt had been stopped by a real Spot interruption after 32 minutes. An amd64 client on a `t3.medium` then updated its 320 packages in 19 minutes without compiling.

Emulation with QEMU is not an option for complete releases. In my test on a `t4g.large`, emulating x86-64 made the `configure` script of bash 50 times slower and compiling single C files 120 to 161 times slower. SQS keeps a job reserved for at most 12 hours.

<a id="minimal"></a>

## Minimal and hardened images

This part is optional. `arm64-minimal` and `amd64-minimal` are targets for a small image that is made for EC2 only: systemd, Portage, the SSM Agent, the CloudWatch agent and a kernel with the drivers of the Nitro System, without initramfs. `arm64-minimal-hardened` and `amd64-minimal-hardened` are the same with the Gentoo profile `hardened` and a hardened kernel.

| Graviton (arm64), T9g | Base image | Minimal | Hardened |
| --- | --- | --- | --- |
| Packages | 411 | 163 | 163 |
| Disk space | 3.6 GB | 0.58 GB | 0.58 GB |
| Kernel and initramfs | 21.7 + 35.2 MB | 4.2 MB, no initramfs | 4.8 MB, no initramfs |
| Kernel modules | 587 MB | 1.7 MB | none, cannot be loaded |

The same AMI starts on Intel and AMD: one kernel for both is at most 0.44 MB larger than separate ones. I tested T9g, T4g, T8i, T3 and T3a, down to the size `nano`.

```bash
bash sources.sh create && bash sources.sh upload                          # sources of both agents, needs Go
bash deploy.sh jobs us-west-2 arm64-minimal arm64
bash deploy.sh config arm64-minimal
bash deploy.sh servers us-west-2 arm64-minimal ami-0123456789abcdef0      # AMI from section 3
bash deploy.sh build us-west-2 arm64-minimal

bash deploy.sh client eu-west-1 arm64-minimal ami-0a1b2c3d4e5f67890       # a client from the AMI of section 3 installs the image on a volume
bash minimal-ami.sh eu-west-1 i-0123456789abcdef0                         # ID of this client, prints the ID of the new AMI
```

The build worker is part of the AMI for build servers. If you built this AMI before Dec 25, 2026, build it again with the current scripts (section 3) before you deploy the servers of these targets. An older worker does not put the kernel configuration together.

There is one client stack per Region. If you have a client already, use another client Region for this.

The image does not have:

- An SSH server or a password for root. Access is through Session Manager, so the instance needs an instance profile and a way to the SSM endpoints. In the subnets of the client VPCs, which reach the internet only over IPv6, set `UseDualStackEndpoint` for the SSM Agent in the user data, as `cloudformation/05-client.yaml` does. Without it, the instance does not appear in Session Manager.
- cloud-init. User data runs once if it is a script. `#cloud-config` is ignored.
- A compiler. The image installs binary packages of your build servers only. To update it, install `gentoo-client.conf` and the key as on every client.
- Drivers for a screen or keyboard, NFS, a packet filter, container networking, tracing, EFA and Nitro Enclaves. Add the options to `kernel/common.config` if you need them.

### Kernel

`kernel/common.config`, `arm64.config` and `amd64.config` name what is needed and why. Everything else is off (`make allnoconfig`). The build server puts them together for exactly the kernel version that it is going to compile. An option that this version does not know, or whose dependencies are missing, is in the build log as `not set: ...`. Look for these lines after the change to a new kernel branch.

To try it yourself, run the script on a Gentoo instance of the same architecture. The result is in `.config`:

```bash
cd /usr/src/linux && bash /path/to/gentoo-on-aws/kernel/make-config > /dev/null      # with "hardened" as an argument for the hardened kernel
```

This also works with the sources from kernel.org: I compiled Linux 7.4 with these files and started it on T9g and T8i.

If you build your own kernel for Graviton, keep `CONFIG_GPIO_PL061`. EC2 sends *stop* and *reboot* through this GPIO controller. Without the driver, my T9g ignored the request and EC2 reset it after about four minutes.

### Hardened

The profile `hardened` changes the defaults of GCC. The build server therefore compiles GCC first, and then every package with this compiler. In Dec 2026, Gentoo lists the profile as `stable` for amd64 and as `dev` for arm64, and has no hardened stage3 archive with glibc for arm64.

Do not expect a big difference in the programs: the normal profile `23.0` already compiles everything with stack protector, PIE, full RELRO and, on amd64, CET. `hardened` adds `_FORTIFY_SOURCE=3` instead of 2 and the assertions of libstdc++. For arm64, I added `-mbranch-protection=standard`, so that functions sign their return address on Graviton3 and later: 140,097 functions in the image instead of 1,705. Most of the protection comes from the kernel and from the settings in `sys-apps/ec2-minimal[hardened]`.

The hardened kernel adds `kernel/hardened.config`. It is based on the configuration of `sys-kernel/gentoo-kernel[hardened]` and the recommendations of the [Kernel Self Protection Project](https://kspp.github.io/Recommended_Settings):

- No loadable modules, the few drivers are built in.
- Lockdown in the mode `confidentiality`: even root cannot load code into the running kernel or read its memory through the usual interfaces.
- Memory is erased when it is freed, the kernel stack at the end of every system call.
- No core dumps, no user namespaces, the kernel log only for root.

[kernel-hardening-checker](https://github.com/a13xp0p0v/kernel-hardening-checker) reports 27 instead of 69 open points for amd64, and 32 instead of 74 for arm64. The remaining ones need Clang or SELinux, concern hardware that these instances do not have, or are used by systemd, Portage and the agents.

The hardened image is not suitable for rootless containers, for `perf` and for software with its own kernel module. Use the base image for them.

## Servers outside AWS

This part is optional. A server in your data center or at another provider can use the same packages over the internet. `cloudformation/06-external-access.yaml` puts CloudFront in front of the replica bucket of one client Region. CloudFront accepts a connection only from a server that presents a client certificate of your own certificate authority (mutual TLS). Bucket and build table stay closed to the internet: CloudFront signs its requests with origin access control (OAC), the bucket lets this one distribution read `releases/`, and a package request goes to a Lambda function in the client VPC, which writes it into the build table.

The animation shows the setup so far, what this part adds, and the way of a requested package:

![Animation: a server outside AWS presents its client certificate to CloudFront, downloads signed packages, requests a missing package through a Lambda function and installs it after the build. CloudFront refuses connections without a valid certificate](images/external-access.gif)

```bash
bash external-ca.sh create                       # on a machine you trust, keep external-ca/ca.key offline
export EXTERNAL_COUNTRIES=DE,AT,CH               # optional: CloudFront answers all other countries with 403
bash deploy.sh external eu-west-1 us-east-1      # the second Region is optional
```

`deploy.sh external` uploads the CA certificate to the replica bucket, so the infrastructure stack needs `ADMIN_ARN`. With a second Region, CloudFront reads from its bucket if the first one returns an error or does not answer. The command prints the address of the distribution.

In a new AWS account, CloudFront can refuse the distribution with `Your account must be verified before you can add new CloudFront resources`. Only AWS Support can lift this block, so open a case and include the message. New accounts can also have a low concurrency quota for Lambda. `deploy.sh external` then deploys the function without its limit of two parallel requests.

`EXTERNAL_COUNTRIES` is an example: I allow only the German-speaking countries Germany, Austria and Switzerland (DACH). Enter the countries your servers are in. Without this setting, there is no restriction by country. The certificate is required in both cases.

The server runs Gentoo with the profile and architecture of the build target, and its CPU has to support the `-march` value in `config/TARGET/portage/make.conf`. It creates its key itself, the key never leaves the server:

```bash
install -d -m 700 /etc/gentoo-client
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$(hostname)" \
  -keyout /etc/gentoo-client/client.key -out /etc/gentoo-client/client.csr
```

Sign the request on the machine with the CA and copy the certificate back to the server as `/etc/gentoo-client/client.crt`:

```bash
bash external-ca.sh sign client.csr 90           # valid for 90 days, prints the serial number
```

Copy `gentoo-client-key.asc` to `/etc/gentoo-client-key.asc` and both client scripts to the server, then install them with `install -m 755 gentoo-client-sync gentoo-request /usr/local/sbin/`. `/etc/gentoo-client.conf` has five lines on such a server:

```bash
TARGET=arm64-base
KEY_FPR=0123456789ABCDEF0123456789ABCDEF01234567
BASE=https://d111111abcdef8.cloudfront.net/releases/arm64-base
CLIENT_CERT=/etc/gentoo-client/client.crt
CLIENT_KEY=/etc/gentoo-client/client.key
```

```bash
gentoo-client-sync && emerge -avuDN @world       # as on a client in AWS
gentoo-request app-misc/tmux                     # a package from config/TARGET/allowed
bash deploy.sh revoke eu-west-1 SERIAL           # on the machine with the AWS CLI: blocks this certificate
```

- `gentoo-client-sync` replaces the binhost configuration (`binrepos.conf`) and the Gentoo ebuild repository of the server. After that, Portage installs only packages from your release. Test this on a server that you can restore.
- The server needs name resolution and outbound HTTPS (TCP 443) over IPv4 or IPv6. It needs no inbound rule and no AWS credentials.
- Without a valid certificate CloudFront closes the connection, so there is no HTTP status. curl reports `Error in the HTTP2 framing layer` or a timeout: in my tests, it took up to 30 seconds until an invalid certificate was refused.
- A revoked certificate was refused about one minute after `deploy.sh revoke`. You can also add the serial number in the CloudFront console, under *Functions* and *KeyValueStores*: in lower case, without colons and leading zeros, with the value `revoked`.
- With the address `cloudfront.net` CloudFront also accepts TLS 1.0 and 1.1. The scripts ask for TLS 1.2 or higher. A higher minimum on the side of CloudFront needs your own domain name and certificate.

I tested this with a server in a VPC of its own in eu-central-1 (`cloudformation/test-external-server.yaml`). It reached CloudFront over IPv4 and IPv6 and installed 315 packages in 19 minutes without compiling. It requested `app-misc/tmux`, the release with the package was available 27 minutes later. CloudFront refused a connection without a certificate, with a certificate of another CA, with an expired and with a revoked certificate. A valid certificate from a country that was not on the list got a 403. The bucket and the function URL answered a request without CloudFront with 403. After I had removed the permission of CloudFront on the first bucket, the releases still arrived from the second one. The request metric of CloudFront did not count 100 attempts without a certificate.

<a id="enclave"></a>

## Signing key in a Nitro Enclave

Optional, and separate from the build servers: they still read their key from Secrets Manager. In this part, `gpg-agent` runs in an enclave. The instance has packages signed there and never sees the private key. The instance needs a type that [supports enclaves](https://docs.aws.amazon.com/enclaves/latest/user/nitro-enclave.html), for example `m7g.large`, and `--enclave-options Enabled=true` at its start.

The source of the Nitro CLI is on GitHub, so its archive has to be in the package bucket first. The build server fetches the crates itself. The ebuild is in `overlay/`, which `deploy.sh config` uploads:

```bash
f=aws-nitro-enclaves-cli-1.5.5.tar.gz
curl -fsSL -o /tmp/$f https://github.com/aws/aws-nitro-enclaves-cli/archive/refs/tags/v1.5.5.tar.gz
aws s3 cp /tmp/$f s3://gentoo-packages-111122223333-us-west-2/distfiles/      # your account ID, in every build Region
printf '%s\n' acct-group/ne app-admin/aws-nitro-enclaves-cli >> config/arm64-base/buildonly
bash deploy.sh config arm64-base && bash deploy.sh build us-west-2 arm64-base
```

As soon as the release is available, on the instance:

```bash
sudo gentoo-client-sync && sudo emerge app-admin/aws-nitro-enclaves-cli
sudoedit /etc/nitro_enclaves/allocator.yaml            # memory_mib: 1024, cpu_count: 1 (2 with two threads per core)
sudo systemctl enable --now nitro-enclaves-allocator
```

Copy `enclave/` to `/root/enclave` on the instance. The next commands run there as root:

```bash
chmod +x build-image enclave-key
./build-image signer.py signer.eif
nitro-cli describe-eif --eif-path signer.eif           # PCR0 for the key policy
```

The KMS key belongs in the Region of the instance. `RoleArn` is the role of the instance:

```bash
aws cloudformation deploy --stack-name gentoo-enclave-key --template-file cloudformation/09-enclave-key.yaml \
  --parameter-overrides RoleArn=ROLE_ARN Measurements=PCR0 TagCreatedBy=NAME TagPurpose=PROJECT TagOwner=NAME
```

Create the signing key once. An enclave accepts one key per start, so start a new one before every `load`:

```bash
export AWS_USE_DUALSTACK_ENDPOINT=true AWS_DEFAULT_REGION=us-west-2 GNUPGHOME=/root/enclave/gnupg
nitro-cli run-enclave --eif-path signer.eif --cpu-count 1 --memory 1024      # wait a few seconds before the next command
./enclave-key new alias/gentoo-enclave-signing key     # key/ contains nothing secret, keep a copy
nitro-cli terminate-enclave --all

nitro-cli run-enclave --eif-path signer.eif --cpu-count 1 --memory 1024
./enclave-key load key
./enclave-key relay key &                              # prints the fingerprint
BINPKG_GPG_SIGNING_GPG_HOME=$GNUPGHOME BINPKG_GPG_SIGNING_KEY=FINGERPRINT gpkg-sign --allow-unsigned FILE.gpkg.tar
```

A new version of GnuPG, Python, OpenSSL, glibc or any other library in the image changes PCR0. Add the new value to `Measurements` before you load the key with the new image, separated by a comma, and remove the old one afterwards.

<a id="fsx-root"></a>

## Root file system on FSx for ONTAP

Optional, and independent of the build servers. A Gentoo instance starts with iPXE from a 1 GiB EBS volume, its root file system is on an iSCSI LUN in a Multi-AZ file system. If its Availability Zone fails, an instance in another zone starts from the same LUN.

**FSx is billed as long as it exists:** about 0.56 USD per hour for the smallest Multi-AZ file system in us-west-2 (Dec 2026), without instances. Delete the stack after a test.

You need a Gentoo AMI for arm64 with systemd, cloud-init, GRUB, the SSM Agent and `sys-kernel/gentoo-kernel-bin`, for example the base AMI from article 2, or an AMI from `ami.sh`. You also need the three tags in `settings.env` and the VPC in this Region. If you have no client Region yet, this creates the VPC without the build servers:

```bash
aws cloudformation deploy --region us-west-2 --stack-name gentoo-infrastructure --template-file cloudformation/03-client-region.yaml \
  --capabilities CAPABILITY_IAM --parameter-overrides ClientRegion=us-west-2 TagCreatedBy=NAME TagPurpose=PROJECT TagOwner=NAME
```

The new subnets take the third /24 network of this VPC, `10.60.2.0/24` in a client Region. I tested it in the VPC of a client Region only.

`stack` takes the first two Availability Zones that offer `t9g.small`, or `t4g.small` if there are less than two. `ZONES="us-west-2b us-west-2c"` and `INSTANCE_TYPE` change this. The helper instance and the instances A and B need 6 vCPUs together. The default [quota](https://docs.aws.amazon.com/ec2/latest/instancetypes/ec2-instance-quotas.html) of an account for On-Demand Standard instances is 5, so request an increase first.

`prepare` checks the kernel options and installs `sys-block/open-iscsi`, `sys-fs/multipath-tools`, `sys-fs/dosfstools` and, if it is missing, `app-admin/awscli` on the helper instance. With an AMI of this series they come from the Gentoo servers. I did not test an AMI that is bound to your build servers: there, these packages and their dependencies have to be part of the release first. The build of `app-admin/awscli` needs more memory than a `t9g.small` has, so the script creates a swap file for it and deletes it afterwards.

```bash
bash fsx-root.sh us-west-2 stack ami-0123456789abcdef0      # subnets, network ACLs, helper instance, file system
bash fsx-root.sh us-west-2 prepare                          # packages on the helper instance, LUN and igroups
bash fsx-root.sh us-west-2 copy                             # copies the Gentoo of the helper instance to the LUN
bash fsx-root.sh us-west-2 move a                           # maps the LUN to instance A
bash fsx-root.sh us-west-2 start a
bash fsx-root.sh us-west-2 show a
```

An outage and the takeover in zone B:

```bash
bash fsx-root.sh us-west-2 counter a                        # test service, writes one line per second to /root/counter.log
bash fsx-root.sh us-west-2 outage zone                      # network ACLs block zone A. outage path: only one path of A
bash fsx-root.sh us-west-2 start b                          # waits in iPXE until it gets the LUN
bash fsx-root.sh us-west-2 move b                           # takes the LUN away from A first
bash fsx-root.sh us-west-2 show b
bash fsx-root.sh us-west-2 outage off
```

- The LUN is always mapped to one instance. Never change this by hand: two instances with the same ext4 file system destroy it.
- Before a planned move, stop the running instance first.
- `copy` deletes everything on the LUN.
- After the outage, stop instance A with `aws ec2 stop-instances --skip-os-shutdown --instance-ids ID`. It has lost its root file system and cannot shut down. After that, `move a` and `start a` bring the server back to zone A.

Clean up: `outage off`, terminate `gentoo-root-a` and `gentoo-root-b`, then delete the stack `gentoo-fsx-root`. FSx makes a final backup when CloudFormation deletes the volume. Delete it separately, it is billed too.

<a id="fsx-dr"></a>

## Disaster recovery in another Region

Optional, and independent of all other parts. A Gentoo server has its root LUN on a Single-AZ file system in the primary Region. SnapMirror replicates the volume every five minutes to a file system in the DR Region. After an outage, the server starts there from the replicated LUN. With `ENCLAVE=yes`, the server also has the [signing key in a Nitro Enclave](#enclave), and a multi-Region KMS key opens it in both Regions.

**FSx is billed as long as it exists:** about 0.30 USD per hour in us-west-2 and 0.32 USD per hour in eu-north-1 for the smallest Single-AZ file system (Dec 2026), without instances.

You need the three tags in `settings.env` and a Gentoo AMI for arm64 in the primary Region, with systemd, cloud-init, GRUB, the SSM Agent and `sys-kernel/gentoo-kernel-bin`. For `ENCLAVE=yes`, it also has to contain `app-admin/aws-nitro-enclaves-cli` from `overlay/`.

```bash
export ENCLAVE=yes                                              # leave this out for a server without an enclave
bash fsx-dr.sh us-west-2 eu-north-1 stack                       # VPC and file system in both Regions
bash fsx-dr.sh us-west-2 eu-north-1 helper ami-0123456789abcdef0
bash fsx-dr.sh us-west-2 eu-north-1 prepare
bash fsx-dr.sh us-west-2 eu-north-1 key                         # enclave: image, KMS key and replica
bash fsx-dr.sh us-west-2 eu-north-1 copy                        # copies the Gentoo of the helper instance to the root LUN
bash fsx-dr.sh us-west-2 eu-north-1 start
bash fsx-dr.sh us-west-2 eu-north-1 signer                      # enclave: creates the signing key once
bash fsx-dr.sh us-west-2 eu-north-1 peer                        # VPC, cluster and SVM peering
bash fsx-dr.sh us-west-2 eu-north-1 mirror                      # DP volume and SnapMirror relationship
bash fsx-dr.sh us-west-2 eu-north-1 show
```

The failover:

```bash
bash fsx-dr.sh us-west-2 eu-north-1 failover
```

- `failover` makes no call to the primary Region. Keep a copy of this repository and of `settings.env` outside of it, and do not run it in a CloudShell of the primary Region.
- The script does not stop the server in the primary Region. If that Region is still up, or as soon as it is back, stop the server there: both have the same signing key.
- The type is `m7g.large` with the enclave and `t4g.small` without it. `INSTANCE_TYPE`, `ZONE_PRIMARY` and `ZONE_DR` change this.
- The VPCs use 10.70.0.0/24 and 10.71.0.0/24 and are only connected to each other.
- There is no failback in the script. Setting the relationship back to `SNAPMIRRORED` overwrites the DR Region with the old state of the primary Region.

Clean up: `bash fsx-dr.sh us-west-2 eu-north-1 clean` deletes everything except the two stacks `gentoo-enclave-key-dr` and their KMS keys. Without these keys, nobody can open the signing key again. If you no longer need it, delete the stack in the DR Region first and schedule the deletion of the replica, then the same for the primary key.

## Costs

The interface endpoints are billed per hour, also without a running build server: about 30 USD per month and build Region with one Availability Zone. A setup without a standby Region (`SECOND=none`) halves this. Compute, storage, data transfer between Regions, DynamoDB and the optional CloudWatch data are billed in addition.

The optional access for servers outside AWS has no charge per hour. CloudFront bills the requests and the data transfer to the internet, Lambda the package requests. The revocation check runs in a CloudFront function that reads a KeyValueStore at every new connection, both are billed per use after their free tier.

Automatic updates add one short Lambda run per day. More important are the additional builds and releases: every release is stored in all your Regions. `KEEP_RELEASES` limits their number. The search for new versions of both agents adds one short CodeBuild run per day.

The KMS key for the enclave is billed per month. The enclave itself has no additional charge.

## Clean up

Delete the stacks in this order. Wait until one is gone before you delete the next one, because they use values of each other:

```bash
aws cloudformation delete-stack --region eu-west-1 --stack-name gentoo-external                   # if you use it
aws cloudformation delete-stack --region eu-west-1 --stack-name gentoo-client                     # in every client Region
aws cloudformation delete-stack --region us-west-2 --stack-name gentoo-updates-arm64-base         # in every build Region, if you use it
aws cloudformation delete-stack --region us-west-2 --stack-name gentoo-agents                     # in the first build Region, if you use it
aws cloudformation delete-stack --region us-west-2 --stack-name gentoo-servers-arm64-base         # in every build Region
aws cloudformation delete-stack --region us-west-2 --stack-name gentoo-jobs-arm64-base            # in every build Region
aws cloudformation delete-stack --region us-west-2 --stack-name gentoo-infrastructure             # in all Regions
```

The templates keep the buckets, the table `gentoo-builds` and the secret, so that no packages or keys are lost by accident. Delete them separately, together with the AMIs and their snapshots.

The stack `gentoo-enclave-key` also keeps its KMS key. Without this key, nobody can open the signing key again. If you no longer need it, delete it with `aws kms schedule-key-deletion`.

## Security

- Never commit the private signing key. `deploy.sh key` stores it in Secrets Manager only and removes the local copy.
- Whoever can run commands on a build server can sign packages. Restrict the access to Session Manager and Run Command for these instances.
- Whoever has `external-ca/ca.key` can issue client certificates that CloudFront accepts. Keep the key offline and use this CA for nothing else.
- A client certificate allows a server to read all releases and to request the packages in `allowed`. It gives no access to AWS. Use one certificate per server, so you can revoke a single one.
- Stage3 archives and cloud images are verified with the Gentoo release key, packages and repository snapshots with your own key. The SSM Agent for the official image and the source code of both agents in `overlay/` are downloaded over HTTPS without a signature check. The `-bin` packages are verified with the keys of AWS.

## Tested

- Complete setup with two build Regions (us-west-2, eu-north-1) and three client Regions (us-east-1, eu-west-1, ap-south-1), arm64 and amd64, including takeover and Spot interruptions.
- Fresh installation of this repository in other Regions (eu-west-3, eu-west-2) without a standby Region, from the deployment to the start of the first build.
- Access for a server outside AWS through CloudFront (eu-west-1 with us-east-1 as the second Region), with a test server in eu-central-1.
- Minimal and hardened images in us-west-2 with Linux 6.18.68: start and a reboot through EC2 on T9g, T4g, T8i, T3 and T3a, volumes and network interfaces attached and detached at run time on T9g, T8i and T3a, Session Manager and the CloudWatch agent on T9g and T8i, and updates with a new kernel. Larger instance sizes and other families were not tested.
- Automatic updates with `arm64-base` in us-west-2 and clients in eu-west-1: scheduled check, build job, build without a new package, update by the timer, waiting client, removal of packages that are not needed, kernel update with restart, the way back with `withdraw`, and the mail of the alarm. In eu-north-1: the check after a takeover of `arm64-base`, and check and build of `amd64-base` with a client that updates by the timer. With `arm64-minimal` and `arm64-minimal-hardened` in us-west-2: a new kernel by the timer and the way back. With a separate target in us-west-2 and `KEEP_RELEASES=2`: the removal of old releases.
- The protection of the SSM Agent against `AWS-UpdateSSMAgent` in us-west-2 on arm64: with the base AMI from `ami.sh prepare`, with an update of a minimal client to the new package, and with a new minimal AMI.
- New versions of the SSM Agent with a separate arm64 target in us-west-2: search, check, build, the mail for a version that cannot be built, update of a client with Run Command and the way back. For the CloudWatch agent, only the search ran, with an older version that the build server then left out. On the same client: both `-bin` packages, and the SSM Agent as a package on the base AMI. On amd64, only the signatures of the `-bin` packages were checked.
- Signing key in the enclave on `m7g.large` in us-west-2: Nitro CLI from the build server, image built twice with the same PCR0, key created and loaded, package signed, export refused, and three calls to KMS that have to fail. Driver and signing also on `m6a.xlarge`, without KMS.
- Root file system on FSx for ONTAP in us-west-2 on `t9g.small` with Linux 6.18.68, with base AMIs that have the AWS CLI and that do not: all steps of `fsx-root.sh` with a new file system, loss of one path, loss of zone A with takeover and way back, stop and start, and a failover of the file servers while Gentoo was running. An automatic takeover and amd64 were not tested.
- Disaster recovery from us-west-2 to eu-north-1 with `ENCLAVE=yes` on `m7g.large` with Linux 6.18.68: all steps of `fsx-dr.sh`, the server stopped without a shutdown of Gentoo, the start in eu-north-1 from the replicated LUN, a package signed there with the same key, and `aws kms decrypt` without an attestation document refused. The way back to the primary Region, a server without an enclave and amd64 were not tested.
- For all 17 Regions in the templates: the services, endpoints and instance types exist (checked on Dec 23, 2026). A build was not run in every Region.

All tests ran in one AWS account. Organization policies, quotas or a customer managed KMS key for EBS encryption by default can require changes in yours.

## Author

Florian Turnwald, [AWS re:Post](https://repost.aws/community/users/USJXkr3qR9RjaO9IxEUVynGg), [LinkedIn](https://www.linkedin.com/in/florian-turnwald-1080945b)

## License

[MIT-0](LICENSE): use, change and share it as you like, no attribution required. Provided without warranty. This is not an official project of AWS or the Gentoo Foundation.
