<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# AWS Orchestration

Stacks that put the Libre DevOps Terraform modules for AWS together for a whole account or
organisation. A stack is driven by YAML files and applied by hand.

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
| Guardrails on every member account: no leaving, no root user, no IAM users or access keys, TLS only | [terraform-aws-organizations-policy](https://github.com/libre-devops/terraform-aws-organizations-policy) |
| Groups and users | [terraform-aws-identity-store](https://github.com/libre-devops/terraform-aws-identity-store) |
| Permission sets, and which group gets each one on which accounts | [terraform-aws-permission-set](https://github.com/libre-devops/terraform-aws-permission-set) |

### What you edit

| File | Holds |
|------|-------|
| [`config/organization.yaml`](./stacks/organization/config/organization.yaml) | Tags, the organizational units and the policies |
| [`config/access.yaml`](./stacks/organization/config/access.yaml) | Groups, permission sets and assignments |
| `people/*.yaml` | The users. Git ignores these files: start from [`people.example.yaml`](./stacks/organization/people.example.yaml) |

The keys are the modules' own input names, so each module's README says what a key does. Where a
module takes an id, the YAML takes a name:

- a policy's `targets` are `root` or the path of an organizational unit, such as
  `Workloads/Production`;
- an assignment names a `group` or a `user`, and its `accounts` are `management` or the name of a
  member account.

The files can be split and renamed as you like: every YAML file in `config` is read, and the same
key in two files fails the plan. [`schema/`](./stacks/organization/schema) has a JSON schema for
each kind of file, which an editor uses for completion and `just yaml` checks.

### Applying it

1. Sign in with `aws login` as an administrator of the management account, and set
   `AWS_TFSTATE_BUCKET` and `AWS_TFSTATE_REGION` to the state bucket of the
   [account bootstrap](https://github.com/libre-devops/terraform-aws-account-bootstrap).
2. `just yaml`, then `just apply`. It shows the plan and applies it when you type `yes`. This
   builds the organisation, its units and its policies, and warns that IAM Identity Center is not
   enabled.
3. Enable IAM Identity Center in the console, which Terraform cannot do: set the Region (top
   right) to the stack's, `eu-west-2` unless you changed `loc`, open IAM Identity Center and
   choose **Enable**. The Region cannot be changed later without deleting the instance. Then, under
   **Settings**, **Authentication**, **Standard authentication**, tick **Send email OTP**: a
   user made by Terraform gets no password email, and this lets them set a password at first
   sign-in. Look at the multi-factor authentication settings on the same tab while you are there.
4. Copy `people.example.yaml` to `people/people.yaml`, put yourself in it, and `just apply`
   again. This builds the groups, the users and the permission sets.
5. Sign in at the AWS access portal URL shown on the IAM Identity Center dashboard. For the CLI,
   `aws configure sso` once and `aws sso login` after that.

No CI job applies a stack: a plan shows account email addresses and the names of real people,
which do not belong in a public log.

### Things to know

- There is no destroy recipe. Destroying this stack would delete the organisation.
- Service control policies and resource control policies do not limit the management account, so
  keep workloads out of it.
- Member accounts are not made here yet. One made elsewhere can be named in `accounts` and sits in
  the root until it is moved to a unit.
- An assignment to a `user` makes the permission set module warn, because one person keeps that
  access until somebody removes it. Groups are the default for that reason. If you hand the
  running of IAM Identity Center to a member account, assign the management account to users:
  whoever can change a group's members there can change who has access to it.
- The stack takes over an organisation that already exists with
  `terraform import module.organization.aws_organizations_organization.this <organisation id>`.

## Azure equivalent

| Azure | AWS | Notes |
|-------|-----|-------|
| Microsoft Entra tenant and its root management group | AWS Organizations organisation and its root | An AWS account stands alone until it creates an organisation. |
| Azure management groups | Organizational units | |
| Azure Policy (deny effect) assigned to a management group | Service control policy | |
| None | Resource control policy | Limits what anyone may do to the resources of member accounts. |
| Microsoft Entra ID users and groups | IAM Identity Center identity store | |
| Azure role definition and role assignment | Permission set and account assignment | |
| Azure subscriptions | AWS accounts | Not made by this stack yet. |

Libre DevOps Azure repository: [azure-tenant](https://github.com/libre-devops/azure-tenant).

## Developing

`just validate` runs the format check, validate, TFLint and Trivy on every stack, `just test` runs
the Terraform tests (a mocked provider and made-up people, no AWS account), and `just yaml` checks
the YAML files against their schemas and that every broken fixture is refused. CI runs the same.
