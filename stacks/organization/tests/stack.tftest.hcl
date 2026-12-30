# The stack with a mocked provider: the committed config, then the fixtures that use every key.
# Nothing here reaches AWS. Every run is a plan, with the mocked ids known at plan: a test that
# applied could not clean up, because Terraform refuses to destroy a protected account.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_ssoadmin_instances" {
    defaults = {
      arns               = []
      identity_store_ids = []
    }
  }

  mock_resource "aws_organizations_organization" {
    defaults = {
      id                 = "o-ab12cd34ef"
      arn                = "arn:aws:organizations::111122223333:organization/o-ab12cd34ef"
      master_account_id  = "111122223333"
      master_account_arn = "arn:aws:organizations::111122223333:account/o-ab12cd34ef/111122223333"
      roots = [{
        id           = "r-ab12"
        arn          = "arn:aws:organizations::111122223333:root/o-ab12cd34ef/r-ab12"
        name         = "Root"
        policy_types = []
      }]
      accounts = [
        {
          id     = "111122223333"
          arn    = "arn:aws:organizations::111122223333:account/o-ab12cd34ef/111122223333"
          name   = "fixture-management"
          email  = "aws@example.com"
          state  = "ACTIVE"
          status = "ACTIVE"
        },
        {
          id     = "444455556666"
          arn    = "arn:aws:organizations::111122223333:account/o-ab12cd34ef/444455556666"
          name   = "workloads-prd"
          email  = "aws+workloads-prd@example.com"
          state  = "ACTIVE"
          status = "ACTIVE"
        },
      ]
    }
  }

  mock_resource "aws_organizations_account" {
    defaults = {
      id  = "555566667777"
      arn = "arn:aws:organizations::111122223333:account/o-ab12cd34ef/555566667777"
    }
  }

  mock_resource "aws_organizations_organizational_unit" {
    defaults = {
      id = "ou-ab12-11111111"
    }
  }

  mock_resource "aws_ssoadmin_permission_set" {
    defaults = {
      arn = "arn:aws:sso:::permissionSet/ssoins-1234567890abcdef/ps-1234567890abcdef"
    }
  }

  mock_resource "aws_identitystore_group" {
    defaults = {
      group_id = "11111111-2222-3333-4444-555555555555"
    }
  }

  mock_resource "aws_identitystore_user" {
    defaults = {
      user_id = "66666666-7777-8888-9999-000000000000"
    }
  }
}

# Before IAM Identity Center is enabled: the organisation, its units and its guardrails are built
# and the stack says what is missing.
run "committed_config_without_identity_center" {
  command = plan

  variables {
    people_path = "tests/fixtures/valid/people-committed-config"
  }

  expect_failures = [check.identity_center_enabled]

  assert {
    condition     = output.identity_center_enabled == false && output.group_ids == null && output.permission_set_arns == null
    error_message = "Nothing of IAM Identity Center should be built before it is enabled."
  }

  assert {
    condition     = sort(keys(output.organizational_unit_ids)) == tolist(["Sandbox", "Security", "Workloads", "Workloads/Non production", "Workloads/Production"])
    error_message = "The committed config should build its five organizational units."
  }

  assert {
    condition     = sort(keys(output.policy_ids)) == tolist(["rcp-ldo-guardrails", "scp-ldo-guardrails"])
    error_message = "The committed config should build its two guardrail policies."
  }

  assert {
    condition     = module.policy.attachments["scp-ldo-guardrails/root"].target_id == "r-ab12" && module.policy.attachments["rcp-ldo-guardrails/root"].target_id == "r-ab12"
    error_message = "A target named root should be the id of the organisation's root."
  }

  assert {
    condition     = toset(output.accounts) == toset(["libre-devops-dev"]) && module.accounts.parent_ids["libre-devops-dev"] == "ou-ab12-11111111"
    error_message = "The committed config should build its account in an organizational unit."
  }

  assert {
    condition     = module.organization.feature_set == "ALL" && length(module.organization.iam_organizations_features) == 2
    error_message = "With no organization section the module's secure defaults should stand."
  }
}

# After: groups and permission sets from the committed config. The people folder holds no users in
# the repository, so the stack says nobody can sign in.
run "committed_config_with_identity_center" {
  command = plan

  variables {
    people_path = "tests/fixtures/valid/people-committed-config"
  }

  override_data {
    target = data.aws_ssoadmin_instances.current
    values = {
      arns               = ["arn:aws:sso:::instance/ssoins-1234567890abcdef"]
      identity_store_ids = ["d-1234567890"]
    }
  }

  expect_failures = [check.somebody_can_sign_in]

  assert {
    condition     = sort(keys(output.group_ids)) == tolist(["Administrators", "Read only"])
    error_message = "The committed config should build its two groups."
  }

  assert {
    condition     = sort(keys(output.permission_set_arns)) == tolist(["AdministratorAccess", "ReadOnlyAccess"])
    error_message = "The committed config should build its two permission sets."
  }

  assert {
    condition     = sort(keys(module.permission_sets[0].assignments)) == tolist(["AdministratorAccess/administrators/libre-devops-dev", "AdministratorAccess/administrators/management", "ReadOnlyAccess/readers/libre-devops-dev", "ReadOnlyAccess/readers/management"])
    error_message = "Each group should get its permission set on the management account and on the member account."
  }
}

# Every key of both schemas, read as meant: names turned into ids, users in their groups.
run "every_key" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/config"
    people_path = "tests/fixtures/valid/people"
  }

  override_data {
    target = data.aws_ssoadmin_instances.current
    values = {
      arns               = ["arn:aws:sso:::instance/ssoins-1234567890abcdef"]
      identity_store_ids = ["d-1234567890"]
    }
  }

  assert {
    condition     = sort(keys(module.policy.attachments)) == tolist(["rcp-fixture-guardrails/root", "scp-fixture-guardrails/Workloads/Production", "scp-fixture-guardrails/root", "scp-fixture-not-actions/Sandbox", "scp-fixture-not-actions/workloads-dev", "tag-fixture-content/root"])
    error_message = "Each target in the YAML should become one attachment, named by its target."
  }

  assert {
    condition     = module.policy.attachments["scp-fixture-not-actions/Sandbox"].target_id == "ou-ab12-11111111"
    error_message = "A target that is the path of an organizational unit should be that unit's id."
  }

  assert {
    condition     = module.policy.attachments["scp-fixture-not-actions/workloads-dev"].target_id == "555566667777"
    error_message = "A target that is the name of an account should be that account's id."
  }

  assert {
    condition     = module.accounts.parent_ids["workloads-dev"] == "ou-ab12-11111111" && module.accounts.parent_ids["sandbox-one"] == "r-ab12"
    error_message = "An account should sit in the unit its parent names, and in the root when it names none."
  }

  assert {
    condition     = nonsensitive(module.accounts.accounts["workloads-dev"].email) == "aws+workloads-dev@example.com"
    error_message = "An account's email address should come from account_emails in the people folder."
  }

  assert {
    condition     = module.tags.tags["Environment"] == "Tst" && module.tags.tags["Project"] == "fixtures"
    error_message = "The tags section should reach the tags module."
  }

  assert {
    condition     = contains(module.organization.enabled_policy_types, "TAG_POLICY")
    error_message = "The organization section should reach the organization module."
  }

  assert {
    condition     = sort(keys(output.group_ids)) == tolist(["Administrators", "Developers"]) && sort(keys(module.identity_store[0].user_ids)) == tolist(["jane.doe", "john.roe"])
    error_message = "The groups and the users of the fixtures should be built."
  }

  assert {
    condition     = sort(keys(module.identity_store[0].membership_ids)) == tolist(["jane.doe/Administrators", "john.roe/Developers"])
    error_message = "Each user should join the groups the YAML lists."
  }

  assert {
    condition = sort(keys(module.permission_sets[0].assignments)) == tolist([
      "AdministratorAccess/administrators/management",
      "AdministratorAccess/administrators/workloads-prd",
      "Developer/developers/workloads-dev",
      "Developer/developers/workloads-prd",
    ])
    error_message = "Each account of each assignment should become one account assignment."
  }

  assert {
    condition     = nonsensitive(module.permission_sets[0].assignments["AdministratorAccess/administrators/workloads-prd"].target_id) == "444455556666"
    error_message = "A member account's name should be that account's id."
  }

  assert {
    condition     = module.permission_sets[0].assignments["Developer/developers/workloads-prd"].principal_type == "GROUP" && module.permission_sets[0].assignments["Developer/developers/workloads-prd"].principal_id == "11111111-2222-3333-4444-555555555555"
    error_message = "An assignment with group should be for that group's id."
  }

  assert {
    condition     = nonsensitive(module.permission_sets[0].assignments["Developer/developers/workloads-dev"].target_id) == "555566667777"
    error_message = "An account made here should be named in an assignment before it exists."
  }

  assert {
    condition     = nonsensitive(module.permission_sets[0].assignments["AdministratorAccess/administrators/management"].target_id) == "111122223333"
    error_message = "management should be the id of the management account."
  }
}
