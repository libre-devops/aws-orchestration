# Empty until IAM Identity Center is enabled in the console, which Terraform cannot do.
data "aws_ssoadmin_instances" "current" {}

locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  config_path = abspath(var.config_path)
  people_path = abspath(var.people_path)

  config_files = [for f in fileset(local.config_path, "**/*.{yaml,yml}") : yamldecode(file("${local.config_path}/${f}"))]
  people_files = [for f in fileset(local.people_path, "**/*.{yaml,yml}") : yamldecode(file("${local.people_path}/${f}"))]

  # Every file's entries, gathered into one map for each section. The same key in two files fails
  # the plan, where merge() would quietly keep the last.
  config = {
    for section in ["tags", "organization", "organizational_units", "accounts", "policies", "groups", "permission_sets"] : section => {
      for entry in flatten([
        for f in local.config_files : [for key, value in try(f[section], {}) : { key = key, value = value }]
      ]) : entry.key => entry.value
    }
  }

  users = {
    for entry in flatten([
      for f in local.people_files : [for key, value in try(f.users, {}) : { key = key, value = value }]
    ]) : entry.key => entry.value
  }

  # An account's email address is private, so it comes from the people folder and not the config.
  account_emails = {
    for entry in flatten([
      for f in local.people_files : [for key, value in try(f.account_emails, {}) : { key = key, value = value }]
    ]) : entry.key => entry.value
  }

  identity_center_enabled = length(data.aws_ssoadmin_instances.current.arns) > 0

  # What an account's parent can name: root, or an organizational unit by its path.
  parent_ids = merge({ root = module.organization.root_id }, module.ou.ids)

  # What a policy's targets can name: a parent, or an account made here by its name.
  policy_target_ids = merge(local.parent_ids, module.accounts.ids)

  # What an assignment's accounts can name: management, an account made here, or any other member
  # account by its name. The ids are sensitive, so a plan does not print them.
  account_ids = merge(
    { for account in module.organization.organization.accounts : account.name => account.id },
    module.accounts.ids,
    { management = module.organization.management_account_id },
  )
}

module "tags" {
  source  = "libre-devops/tags/aws"
  version = "~> 6.0"

  # Left out of the YAML, the environment is the Terraform workspace.
  environment = try(local.config.tags.environment, null)
  cost_centre = try(local.config.tags.cost_centre, "platform")
  owner       = try(local.config.tags.owner, "platform")

  deployed_branch = var.deployed_branch
  deployed_repo   = var.deployed_repo

  # A tag that changes at every plan would show every unit and policy as changed each time.
  include_timestamp_tags = false

  additional_tags = merge(
    { Application = "aws-orchestration", ManagedBy = "Terraform" },
    try(local.config.tags.additional_tags, {}),
  )
}

# The organisation. A setting the YAML leaves out is null here, which gives the module's default:
# all features, service and resource control policies, IAM Identity Center trusted, central root
# access.
module "organization" {
  source  = "libre-devops/organization/aws"
  version = "~> 6.0"

  feature_set                   = try(local.config.organization.feature_set, null)
  enabled_policy_types          = try(local.config.organization.enabled_policy_types, null)
  aws_service_access_principals = try(local.config.organization.aws_service_access_principals, null)
  iam_organizations_features    = try(local.config.organization.iam_organizations_features, null)
}

# The whole tree of organizational units, by path.
module "ou" {
  source  = "libre-devops/organizational-unit/aws"
  version = "~> 6.0"

  parent_id = module.organization.root_id
  tags      = module.tags.tags

  organizational_units = { for path, unit in local.config.organizational_units : path => try({ tags = unit.tags }, {}) }
}

# Member accounts, each the equivalent of an Azure subscription. The YAML names the parent, root or
# the path of an organizational unit, and the email address comes from the people folder. An account
# cannot be closed or replaced by a plan unless its prevent_destroy is set to false.
module "accounts" {
  source = "git::https://github.com/libre-devops/terraform-aws-account.git?ref=50ee8efd5908fe77cfecc17409d2319792a370bc"

  tags = module.tags.tags

  accounts = {
    for name, account in local.config.accounts : name => merge(
      { for key, value in account : key => value if key != "parent" },
      {
        # An account with no address under account_emails in the people folder stops the plan:
        # the module refuses the empty address, and the accounts output says which one is missing.
        email     = try(local.account_emails[name], "")
        parent_id = local.parent_ids[try(account.parent, "root")]
      },
    )
  }
}

# Guardrails and other policies. The YAML names each target (root, the path of an organizational
# unit or an account made here) and the ids are filled in here.
module "policy" {
  source  = "libre-devops/organizations-policy/aws"
  version = "~> 6.0"

  tags = module.tags.tags

  policies = {
    for name, policy in local.config.policies : name => merge(policy, {
      targets = { for target in try(policy.targets, []) : target => local.policy_target_ids[target] }
    })
  }
}

# Groups, and the people in the people folder, once IAM Identity Center is enabled.
module "identity_store" {
  count = local.identity_center_enabled ? 1 : 0

  source  = "libre-devops/identity-store/aws"
  version = "~> 6.0"

  identity_store_id = one(data.aws_ssoadmin_instances.current.identity_store_ids)
  region            = local.region

  groups = local.config.groups
  users  = local.users
}

# Permission sets, and who gets each one on which accounts. The YAML names a group or a user and
# the accounts, and the ids are filled in here.
module "permission_sets" {
  count = local.identity_center_enabled ? 1 : 0

  source  = "libre-devops/permission-set/aws"
  version = "~> 6.0"

  instance_arn = one(data.aws_ssoadmin_instances.current.arns)
  region       = local.region
  tags         = module.tags.tags

  permission_sets = {
    for name, set in local.config.permission_sets : name => merge(set, {
      assignments = {
        for label, assignment in try(set.assignments, {}) : label => {
          principal_id   = can(assignment.group) ? module.identity_store[0].group_ids[assignment.group] : module.identity_store[0].user_ids[assignment.user]
          principal_type = can(assignment.group) ? "GROUP" : "USER"
          accounts       = { for account in assignment.accounts : account => local.account_ids[account] }
        }
      }
    })
  }
}
