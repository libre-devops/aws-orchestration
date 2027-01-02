<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# AWS Orchestration

Stacks that put the Libre DevOps Terraform modules for AWS together: one for a whole organisation,
applied by hand, and three for workloads, deployed and destroyed from GitHub Actions. A stack is
driven by YAML files.

[![CI](https://github.com/libre-devops/aws-orchestration/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/aws-orchestration/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/libre-devops/aws-orchestration)](./LICENSE)

---

## Organisation and sign-in

[`stacks/organization`](./stacks/organization) turns one AWS account into an organisation that
people sign in to through IAM Identity Center, so nobody uses the root user or an access key.
Everything it builds is free.

| It builds | With |
|-----------|------|
| The organisation: all features, service and resource control policies turned on, central root access | [terraform-aws-organization](https://github.com/libre-devops/terraform-aws-organization) |
| The tree of organizational units | [terraform-aws-organizational-unit](https://github.com/libre-devops/terraform-aws-organizational-unit) |
| Member accounts, each the equivalent of an Azure subscription, which no plan can close or replace by accident | [terraform-aws-account](https://github.com/libre-devops/terraform-aws-account) |
| Guardrails on every member account: no leaving, no root user, no IAM users or access keys, TLS only | [terraform-aws-organizations-policy](https://github.com/libre-devops/terraform-aws-organizations-policy) |
| Groups and users | [terraform-aws-identity-store](https://github.com/libre-devops/terraform-aws-identity-store) |
| Permission sets, and which group gets each one on which accounts | [terraform-aws-permission-set](https://github.com/libre-devops/terraform-aws-permission-set) |

### What you edit

| File | Holds |
|------|-------|
| [`config/organization.yaml`](./stacks/organization/config/organization.yaml) | Tags, the organizational units, the member accounts and the policies |
| [`config/access.yaml`](./stacks/organization/config/access.yaml) | Groups, permission sets and assignments |
| `people/*.yaml` | The users, and the email address of each member account. Git ignores these files: start from [`people.example.yaml`](./stacks/organization/people.example.yaml) |

The keys are the modules' own input names, so each module's README says what a key does. Where a
module takes an id, the YAML takes a name:

- an account's `parent` and a policy's `targets` are `root` or the path of an organizational unit,
  such as `Workloads/Production`, and a target can also be the name of an account;
- an assignment names a `group` or a `user`, and its `accounts` are `management` or the name of a
  member account.

The files can be split and renamed as you like: every YAML file in `config` is read, and the same
key in two files fails the plan. [`schema/`](./stacks/organization/schema) has a JSON schema for
each kind of file, which an editor uses for completion and `just yaml` checks.

### Applying it

1. Sign in with `aws login` as an administrator of the management account, and set
   `AWS_TFSTATE_BUCKET` and `AWS_TFSTATE_REGION` to the state bucket of the
   [account bootstrap](https://github.com/libre-devops/terraform-aws-account-bootstrap).
2. Copy `people.example.yaml` to `people/people.yaml` and give each account in the config its own
   email address under `account_emails`. Leave `users` out for now.
3. `just yaml`, then `just apply`. It shows the plan and applies it when you type `yes`. This
   builds the organisation, its units, its accounts and its policies, and warns that IAM Identity
   Center is not enabled.
4. Enable IAM Identity Center in the console, which Terraform cannot do: set the Region (top
   right) to the stack's, `eu-west-2` unless you changed `loc`, open IAM Identity Center and
   choose **Enable**. The Region cannot be changed later without deleting the instance. Then, under
   **Settings**, **Authentication**, **Standard authentication**, tick **Send email OTP**: a
   user made by Terraform gets no password email, and this lets them set a password at first
   sign-in. Look at the multi-factor authentication settings on the same tab while you are there.
5. Put yourself under `users` in `people/people.yaml` and `just apply` again. This builds the
   groups, the users and the permission sets.
6. Sign in at the AWS access portal URL shown on the IAM Identity Center dashboard. For the CLI,
   `aws configure sso` once and `aws sso login` after that.

No CI job applies a stack: a plan shows account email addresses and the names of real people,
which do not belong in a public log.

### Things to know

- There is no destroy recipe. Destroying this stack would delete the organisation.
- Service control policies and resource control policies do not limit the management account, so
  keep workloads out of it.
- A member account is made with the email address you give it under `account_emails`, and AWS
  writes to that address. An address belongs to one AWS account, for good. The new account has no
  root user password, and with central root access on, which is the default here, nobody has to
  set one.
- A plan cannot close or replace an account unless its `prevent_destroy` is set to `false`. Read
  [terraform-aws-account](https://github.com/libre-devops/terraform-aws-account) before you do.
- A fresh clone has the config's accounts but no addresses for them, so the first plan says which
  are missing. Give each one an address, or take the account out of the config.
- An assignment to a `user` makes the permission set module warn, because one person keeps that
  access until somebody removes it. Groups are the default for that reason. If you hand the
  running of IAM Identity Center to a member account, assign the management account to users:
  whoever can change a group's members there can change who has access to it.
- The stack takes over an organisation that already exists with
  `terraform import module.organization.aws_organizations_organization.this <organisation id>`.

## Linux web service

[`stacks/linux-web`](./stacks/linux-web) is a web service on Linux that nothing outside its VPC can
reach, built to be deployed, looked at and destroyed. The instances have no public address, no SSH
key and, unless you ask for a NAT gateway, no way out of the VPC at all.

| It builds | With |
|-----------|------|
| A VPC with two private subnets in two Availability Zones | [terraform-aws-vpc](https://github.com/libre-devops/terraform-aws-vpc) |
| Its flow logs, to the bucket below | [terraform-aws-flow-log](https://github.com/libre-devops/terraform-aws-flow-log) |
| With `network.egress = nat`, a route table for the private subnets and one for the NAT gateway's subnet | [terraform-aws-route-table](https://github.com/libre-devops/terraform-aws-route-table) |
| With `network.egress = nat`, a NAT gateway and its address | [terraform-aws-nat-gateway](https://github.com/libre-devops/terraform-aws-nat-gateway), [terraform-aws-elastic-ip](https://github.com/libre-devops/terraform-aws-elastic-ip) |
| Interface endpoints for AWS Systems Manager, which take only this account's credentials | [terraform-aws-vpc-endpoint](https://github.com/libre-devops/terraform-aws-vpc-endpoint) |
| Four security groups, each letting through only what the next one needs | [terraform-aws-security-group](https://github.com/libre-devops/terraform-aws-security-group) |
| An Auto Scaling group of Amazon Linux 2023 instances that follows their CPU | [terraform-aws-autoscaling-group](https://github.com/libre-devops/terraform-aws-autoscaling-group) |
| Their image: the newest Amazon Linux 2023 for the processor of the instance type | [terraform-aws-ami-calculator](https://github.com/libre-devops/terraform-aws-ami-calculator) |
| An internal application load balancer: HTTPS on TLS 1.2 and 1.3, HTTP only as a redirect | [terraform-aws-lb](https://github.com/libre-devops/terraform-aws-lb) |
| The listener's certificate, self-signed unless you bring one | [terraform-aws-acm-certificate](https://github.com/libre-devops/terraform-aws-acm-certificate) |
| A setting in Parameter Store that the instances read when they start | [terraform-aws-ssm-parameter](https://github.com/libre-devops/terraform-aws-ssm-parameter) |
| A Lambda function inside the VPC that asks the load balancer for the page | [terraform-aws-lambda-function](https://github.com/libre-devops/terraform-aws-lambda-function) |
| The roles of the instances and of the function | [terraform-aws-iam-role](https://github.com/libre-devops/terraform-aws-iam-role) |
| A bucket for the flow logs and the load balancer's access logs, and the function's log group | [terraform-aws-s3-bucket](https://github.com/libre-devops/terraform-aws-s3-bucket), [terraform-aws-cloudwatch-log-group](https://github.com/libre-devops/terraform-aws-cloudwatch-log-group) |

### What you edit

[`config/linux-web.yaml`](./stacks/linux-web/config/linux-web.yaml), which fits
[`schema/config.schema.json`](./stacks/linux-web/schema/config.schema.json). Every key can be left out.

| Key | What it decides |
|-----|-----------------|
| `stack.protected` | `false` for a stack that is destroyed again. `true` turns on the load balancer's deletion protection and keeps the log bucket while it holds logs. |
| `network.egress` | `endpoints`: no way out of the VPC. `nat`: a NAT gateway, for instances that have to reach the internet. |
| `network.cidr_block` | The range of the VPC, from /16 to /19. The subnets are 8 bits smaller, and a load balancer needs /27 or larger. |
| `fleet` | The instance type, the fewest and the most instances, and the CPU percentage the group aims for. The image is arm64 for a Graviton type and x86_64 for the others. |
| `page.greeting` | What the page says. A new greeting replaces the instances one after the other. |
| `listener` | The name the certificate is for, and the id of a certificate of your own in AWS Certificate Manager. |

### Deploying it

**Linux web - deploy** plans and applies the stack in the workload account, then shows that it works:

1. The apply is done when the instances answer the load balancer's health check.
2. [`scripts/linux-web-check.sh`](./scripts/linux-web-check.sh) has Systems Manager run a command on
   every instance, and calls the function, which gets the page over HTTPS from inside the VPC and
   says which instances answered.
3. A second plan has to find nothing to change.

Tick `destroy_after` for a run that ends with nothing left. Otherwise **Linux web - destroy** takes
the stack down, with the logs in its bucket.

```bash
gh workflow run linux-web-deploy.yml -f workspace=dev -f destroy_after=true
```

Signed in to the workload account yourself, with `AWS_TFSTATE_BUCKET` and `AWS_TFSTATE_REGION` set
to its state bucket, `TF_WORKSPACE=dev just plan linux-web`, `TF_WORKSPACE=dev just apply linux-web`
and `just linux-web-check` do the same against the same state.

### Things to know

- While it is up the stack costs about 10 US cents an hour with either kind of egress, at London's
  on-demand prices in December 2026. Billed by the hour: the
  [load balancer](https://aws.amazon.com/elasticloadbalancing/pricing/), the
  [interface endpoints](https://aws.amazon.com/privatelink/pricing/) (three, each in two zones) or
  the [NAT gateway](https://aws.amazon.com/vpc/pricing/) and its address, and the
  [instances](https://aws.amazon.com/ec2/pricing/on-demand/). The **Leftovers** workflow fails while
  the stack is up, which is what it is for.
- A destroy takes about 25 minutes. Everything that is billed is gone in the first three. The rest
  is a wait for the network interfaces of the probe: Lambda needs
  [up to 20 minutes to delete them](https://docs.aws.amazon.com/lambda/latest/dg/configuration-vpc.html#configuration-vpc-enis),
  and until then the subnets and the probe's security group cannot be deleted. The stack gives
  those deletes 45 minutes.
- The page is served by Python from the image, a stand-in for an application, so the instances
  download nothing. An application that has to download packages needs `egress: nat`.
- To open the page from your own machine, forward a port through an instance:
  `aws ssm start-session --target <instance id> --document-name AWS-StartPortForwardingSession --parameters portNumber=8080,localPortNumber=8080`.
  It needs the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html).
- The self-signed certificate's private key is in the Terraform state, and nothing but the probe
  trusts it. For a service that stays, request a certificate in AWS Certificate Manager with
  [terraform-aws-acm-certificate](https://github.com/libre-devops/terraform-aws-acm-certificate),
  and give its id in `listener.certificate_id`.
- A plan warns about what a stack that is built to be destroyed leaves off: deletion protection,
  a bucket that is deleted with its logs, and the self-signed certificate. With
  `stack.protected: true` and a certificate of your own it warns about nothing.
- A new Amazon Linux image changes the launch template at the next deployment, and the group then
  replaces its instances a few at a time, as it does for a new greeting or instance type.
- The first Auto Scaling group of an account can fail to start its first instance with
  `Authentication Failure`, while AWS makes the service's own role. Deploy again.
- A protected stack is not destroyed until `stack.protected` is `false` again and deployed.

## Linux servers configured by Ansible

[`stacks/linux-ansible`](./stacks/linux-ansible) is private Linux servers that Ansible roles from
Galaxy configure in the apply that builds them. A server has no public address, no SSH key and no
inbound rule. The roles reach it through an SSH session that AWS Systems Manager Session Manager
carries, which the apply opens and closes.

| It builds | With |
|-----------|------|
| A VPC with two private subnets in two Availability Zones | [terraform-aws-vpc](https://github.com/libre-devops/terraform-aws-vpc) |
| A route table for the private subnets and one for the NAT gateway's subnet | [terraform-aws-route-table](https://github.com/libre-devops/terraform-aws-route-table) |
| A NAT gateway as their way out, and its address | [terraform-aws-nat-gateway](https://github.com/libre-devops/terraform-aws-nat-gateway), [terraform-aws-elastic-ip](https://github.com/libre-devops/terraform-aws-elastic-ip) |
| Its flow logs, to the bucket below | [terraform-aws-flow-log](https://github.com/libre-devops/terraform-aws-flow-log) |
| One security group, which lets nothing in | [terraform-aws-security-group](https://github.com/libre-devops/terraform-aws-security-group) |
| The servers, each with the operating system, instance type and zone the YAML gives it | [terraform-aws-ec2-instance](https://github.com/libre-devops/terraform-aws-ec2-instance) |
| Their images: the newest one of each operating system for the processor of the instance type, or the one you name | [terraform-aws-ami-calculator](https://github.com/libre-devops/terraform-aws-ami-calculator) |
| The role that lets Systems Manager manage the servers | [terraform-aws-iam-role](https://github.com/libre-devops/terraform-aws-iam-role) |
| A bucket for the flow logs | [terraform-aws-s3-bucket](https://github.com/libre-devops/terraform-aws-s3-bucket) |
| The session, open for the length of the apply | [terraform-aws-ssm-session](https://github.com/libre-devops/terraform-aws-ssm-session) |
| The role runs: `libre_devops.python` first, then the roles of the YAML | [terraform-ansible-role](https://github.com/libre-devops/terraform-ansible-role) |

### What you edit

[`config/linux-ansible.yaml`](./stacks/linux-ansible/config/linux-ansible.yaml), which fits
[`schema/config.schema.json`](./stacks/linux-ansible/schema/config.schema.json). Only `servers` has
to be there.

| Key | What it decides |
|-----|-----------------|
| `servers` | The servers, by name. Each has an `os` (a name from the [catalogue of the AMI calculator](https://github.com/libre-devops/terraform-aws-ami-calculator#the-catalogue), such as `AmazonLinux2023`, `Ubuntu24.04`, `RHEL9` or `AlmaLinux9`), an `instance_type`, a `zone` (`a` or `b`), and an `image` when it has to stay on one. |
| A server's `key_delivery` | How the session's SSH key reaches it. `instance-connect`: EC2 Instance Connect keeps the key for 60 seconds. `run-command`: Run Command writes it for the length of the session, for an image without EC2 Instance Connect. Left out, the first for Amazon Linux 2023 and Ubuntu and the second for every other system. |
| `configure.roles` | Galaxy roles, each with its version, run in this order on every server. |
| `configure.vars` | The roles' variables, as you would write them in a playbook. |
| `configure.ready_timeout`, `configure.session_timeout` | How long to wait for a new server, and after how long nothing of a session is left even if nothing closed it. |
| `network` | The range of the VPC, from /16 to /20, and the ports the servers reach the internet on: 443 unless you add to it. |
| `stack.protected` | `false` for a stack that is destroyed again. `true` makes EC2 refuse to terminate the servers and keeps the log bucket while it holds logs. |

### Deploying it

**Linux Ansible - deploy** plans and applies the stack in the workload account with
`configure = true`, then shows what came of it:

1. The apply builds the servers, opens the session, runs the roles and closes the session.
2. The session's close script runs whatever happened before, so a role that failed leaves no
   session open and no key behind.
3. [`scripts/linux-ansible-check.sh`](./scripts/linux-ansible-check.sh) asks the servers
   themselves, through Run Command and not through Ansible: Python answers, `sshd` runs with every
   setting the YAML gives `libre_devops.ssh_bootstrap`, and no key of a session is left. It also
   checks that no server has a public address, a key pair or an inbound rule, and that no session
   is still open.

Tick `destroy_after` for a run that ends with nothing left. Otherwise **Linux Ansible - destroy**
takes the stack down, with the logs in its bucket.

```bash
gh workflow run linux-ansible-deploy.yml -f workspace=dev -f destroy_after=true
```

Signed in to the workload account yourself, with `AWS_TFSTATE_BUCKET` and `AWS_TFSTATE_REGION` set
to its state bucket, `TF_WORKSPACE=dev TF_VAR_configure=true just apply linux-ansible` and
`just linux-ansible-check` do the same against the same state. Your machine then needs what the
session does: the AWS CLI version 2, the
[Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html),
`ssh`, `jq` and Ansible.

### Things to know

- While it is up the stack costs under 10 US cents an hour with the two servers of the committed
  config, at London's on-demand prices in December 2026: the
  [NAT gateway](https://aws.amazon.com/vpc/pricing/) and its address, which are most of it, and
  the [servers](https://aws.amazon.com/ec2/pricing/on-demand/). A session costs nothing. The
  **Leftovers** workflow fails while the stack is up, which is what it is for.
- A deployment of the committed config takes about five minutes, and a destroy about two.
- Without `TF_VAR_configure=true` an apply builds or updates the servers and configures nothing.
  After an apply with it, such an apply takes the session and the role runs out of the state, and
  changes nothing on the servers.
- The roles run at every deployment. A role that is written to be run twice changes nothing the
  second time.
- A newer image of an operating system replaces its server at the next deployment, and the roles
  then configure the new one. A server with an `image` stays on that image.
- The servers reach the internet through the NAT gateway, on port 443 only: Systems Manager, and
  package repositories that are read over HTTPS. Add a port to `network.egress_ports` for a
  repository that is read over another one, such as 80 for plain HTTP.
- The identity that runs the apply needs to start sessions on the servers. The deployment role of
  the account bootstrap is an administrator. For one that is not,
  `terraform output -raw operator_policy_json` gives the policy for exactly these servers. It
  names the account, so it is a sensitive output and no log shows it.
- A plan warns that the log bucket is deleted with its logs, which is right for a stack that is
  built to be destroyed. With `stack.protected: true` it warns about nothing.
- A protected stack is not destroyed until `stack.protected` is `false` again and deployed.

## Events: a bucket, queues and a function

[`stacks/events`](./stacks/events) tells queues and a function what happens in an account, built to be
deployed, looked at and destroyed. It is the AWS half of a SIEM that reads its logs from AWS, both
ways round. A connector that pulls polls the objects queue, which says which files have landed in the
bucket. A push starts at an EventBridge rule, which hands an event to a function as it happens.

| It builds | With |
|-----------|------|
| A bucket that tells a queue of every new object under `incoming/`, and EventBridge of everything | [terraform-aws-s3-bucket](https://github.com/libre-devops/terraform-aws-s3-bucket) |
| Three queues, each of which takes from one service: `objects` from the bucket, `ticks` from a rule on a schedule, and `undelivered`, the dead-letter queue of the rules. The first two have one of their own as well, for a message that is read five times and never deleted | [terraform-aws-sqs-queue](https://github.com/libre-devops/terraform-aws-sqs-queue) |
| Two rules on the default event bus: one sends to the ticks queue on a schedule, the other hands the event of each new object to the function | [terraform-aws-eventbridge](https://github.com/libre-devops/terraform-aws-eventbridge) |
| A Lambda function that writes one line about each event | [terraform-aws-lambda-function](https://github.com/libre-devops/terraform-aws-lambda-function) |
| Its log group, and a role that can write to it and do nothing else | [terraform-aws-cloudwatch-log-group](https://github.com/libre-devops/terraform-aws-cloudwatch-log-group), [terraform-aws-iam-role](https://github.com/libre-devops/terraform-aws-iam-role) |
| A KMS key for the queues, when you ask for one | [terraform-aws-kms-key](https://github.com/libre-devops/terraform-aws-kms-key) |

### What you edit

[`config/events.yaml`](./stacks/events/config/events.yaml), which fits
[`schema/config.schema.json`](./stacks/events/schema/config.schema.json). Every key can be left out.

| Key | What it decides |
|-----|-----------------|
| `stack.protected` | `false` for a stack that is destroyed again. `true` keeps the bucket while it holds objects. |
| `schedule.rate` | How often the rule sends to the ticks queue, such as `1 minute`, `5 minutes` or `1 hour`. |
| `queues.customer_key` | `false`: SQS encrypts the queues with a key it owns. `true`: a KMS key of the stack's own, whose policy lets S3 and EventBridge use it. |
| `queues.source_account_condition` | `true`: the queue policies ask EventBridge for this account (`aws:SourceAccount`) as well as for the rule (`aws:SourceArn`). `false`: for the rule only. S3 is always asked for both. |

### Deploying it

**Events - deploy** plans and applies the stack in the workload account, then shows that it works:

1. [`scripts/events-check.sh`](./scripts/events-check.sh) puts a small object in the bucket. It waits
   for the objects queue to name it and for the function to write a line about it.
2. It waits for a tick in the ticks queue, and looks in the undelivered queue, which has to be empty.
   Every step runs, whatever came of the one before, and a table at the end says what arrived.
3. A second plan has to find nothing to change.

Tick `destroy_after` for a run that ends with nothing left. Otherwise **Events - destroy** takes the
stack down, with the objects in its bucket and the messages in its queues.

```bash
gh workflow run events-deploy.yml -f workspace=dev -f destroy_after=true
```

Signed in to the workload account yourself, with `AWS_TFSTATE_BUCKET` and `AWS_TFSTATE_REGION` set
to its state bucket, `TF_WORKSPACE=dev just plan events`, `TF_WORKSPACE=dev just apply events` and
`just events-check` do the same against the same state.

### Things to know

- Nothing is billed by the hour with the committed config. What is left is pennies:
  [SQS requests](https://aws.amazon.com/sqs/pricing/), the
  [events of S3 that go to EventBridge](https://aws.amazon.com/eventbridge/pricing/),
  [Lambda](https://aws.amazon.com/lambda/pricing/) and the objects in the bucket. With
  `customer_key: true` there is a [KMS key](https://aws.amazon.com/kms/pricing/) as well, 1 US dollar a
  month billed by the hour, and the **Leftovers** workflow fails while it is there.
- S3 takes [about five minutes](https://docs.aws.amazon.com/AmazonS3/latest/userguide/enable-event-notifications-eventbridge.html)
  to act on the notifications of a new bucket. The check waits until the bucket is that old.
- The check waits 150 seconds for a tick, and counts only one that was sent after the ticks queue last
  changed. With a `rate` of more than two minutes it can fail just after a deployment.
- The undelivered queue has the same encryption and the same kind of policy as the ticks queue. An
  event that neither of them takes is lost, and the undelivered queue is then empty. So when no tick
  arrives, the check prints the rule's metrics, `InvocationsFailedToBeSentToDlq` among them.
- `customer_key: true` set back to `false` deletes the key.
  [Messages that were encrypted with it](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/sqs-key-management.html)
  cannot be read after that, so empty the queues first, or destroy the stack and deploy it again.
- Nothing reads the queues but the check. A message in `objects` or `ticks` is deleted after four
  days, and one in a dead-letter queue after 14.
- A connector needs a role of its own, which may read the objects queue and the bucket. The stack makes
  none.
- A plan warns that the bucket is deleted with its objects, unless `stack.protected` is `true`, and
  that EventBridge is not asked for the account, when `source_account_condition` is `false`.
- A destroy of a protected stack fails at the bucket while it holds objects, and the rules and the
  function can be gone by then. Set `stack.protected` to `false` and deploy before you destroy it.

## Leftovers

Stacks and module tests in the workload account are built to be destroyed. The **Leftovers** workflow
checks that they were: every morning, and on demand, it looks in every Region the account has enabled
for what is billed while it exists (instances, NAT gateways, addresses, load balancers, VPN
connections, VPC endpoints other than gateway ones, Resolver endpoints, transit gateway attachments,
resource gateways, volumes, snapshots, keys, secrets, databases, Route 53 hosted zones and health
checks) and fails when it finds any. It also lists what has no charge but should have gone with a
stack. It only reads, and prints kinds and names, never
ids. Signed in yourself, `just leftovers` runs the same [script](./scripts/leftovers.sh).

## Validate policy

An IAM policy is checked with [IAM Access Analyzer](https://docs.aws.amazon.com/IAM/latest/UserGuide/access-analyzer-policy-validation.html)
before it goes into a module, an example or a stack. The **Validate policy** workflow does that from
GitHub: give it a JSON array of policies, each with a `name`, a `type` (`IDENTITY_POLICY` unless it
says otherwise) and the `document`, and it lists what Access Analyzer finds and fails on an error or a
security warning. It creates nothing. The policies are printed in the log of the run, so send them
with placeholder account numbers. Signed in yourself, `just validate-policy <file>` runs the same
[script](./scripts/validate-policy.sh).

## Azure equivalent

| Azure | AWS | Notes |
|-------|-----|-------|
| Microsoft Entra tenant and its root management group | AWS Organizations organisation and its root | An AWS account stands alone until it creates an organisation. |
| Azure management groups | Organizational units | |
| Azure Policy (deny effect) assigned to a management group | Service control policy | |
| None | Resource control policy | Limits what anyone may do to the resources of member accounts. |
| Microsoft Entra ID users and groups | IAM Identity Center identity store | |
| Azure role definition and role assignment | Permission set and account assignment | |
| Azure subscriptions | AWS accounts | |
| Virtual network, subnets and NSG flow logs | VPC, subnets and VPC flow logs | |
| Route table | Route table | A subnet with none of its own is on the VPC's main route table, which the stacks leave empty. |
| Network security group | Security group | A security group belongs to a network interface, not to a subnet. |
| Private endpoint | Interface VPC endpoint (AWS PrivateLink) | |
| Virtual machine scale set | EC2 Auto Scaling group with a launch template | |
| Marketplace image reference (publisher, offer, SKU) | Amazon Machine Image id | Both come from a calculator module, by the short name of the operating system. |
| Application Gateway | Application Load Balancer | |
| Azure Bastion and Run Command | AWS Systems Manager Session Manager and Run Command | Nothing to deploy, and no inbound rule. |
| Azure Bastion native client tunnel, opened for a pipeline run | SSH session through Session Manager (`AWS-StartSSHSession`) | Both come from a session module, which gives Ansible its hosts and closes what it opened. |
| Microsoft Entra ID login for Linux, with a short-lived SSH certificate | EC2 Instance Connect, with a public key that lasts 60 seconds | Neither leaves a key on the machine. |
| Key Vault certificate | AWS Certificate Manager certificate | |
| App Configuration, Key Vault secret | Systems Manager Parameter Store | |
| Azure Functions | AWS Lambda | |
| Event Grid system topic of a storage account, with a subscription to a Storage queue or a Service Bus queue | S3 event notification to an Amazon SQS queue | The bucket tells the queue itself. |
| Event Grid subscription to a function | Amazon EventBridge rule with a Lambda function as its target | |
| Timer trigger of Azure Functions | EventBridge rule on a schedule | |
| Service Bus dead-letter queue | Amazon SQS dead-letter queue | A queue of its own, which a rule can use as well. |
| Storage account for diagnostic logs | S3 bucket | |

Libre DevOps Azure repositories: [azure-tenant](https://github.com/libre-devops/azure-tenant) for
the organisation stack, and [azure-orchestration](https://github.com/libre-devops/azure-orchestration)
for the workload stacks.

## Developing

`just validate` runs the format check, validate, TFLint and Trivy on every stack, `just test` runs
the Terraform tests (a mocked provider and made-up people, no AWS account), the tests of the
linux-web probe and those of the events function, and `just yaml` checks the YAML files against their
schemas and that every broken fixture is refused. CI runs the same.
