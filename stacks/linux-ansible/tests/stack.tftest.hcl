# The stack with a mocked provider: the committed config, then the fixtures. Nothing here reaches
# AWS and no session opens. Every run is a plan, with the mocked ids known at plan.
#
# A warning from a module's check fails a run, and a test can expect only the stack's own checks.
# A stack that is not protected is one the bucket module warns about, so the runs of such a config
# put a made-up output in the place of that module. The fixture with every key is protected, and
# plans the module itself.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "eu-west-2"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_data "aws_availability_zones" {
    defaults = {
      names = ["eu-west-2a", "eu-west-2b", "eu-west-2c"]
    }
  }

  mock_data "aws_ec2_instance_type" {
    defaults = {
      supported_architectures = ["arm64"]
    }
  }

  mock_data "aws_ssm_parameter" {
    defaults = {
      insecure_value = "ami-0123456789abcdef0"
    }
  }

  mock_data "aws_ami" {
    defaults = {
      id               = "ami-0123456789abcdef0"
      name             = "mocked-image-arm64"
      architecture     = "arm64"
      root_device_name = "/dev/xvda"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_vpc" {
    defaults = {
      id         = "vpc-0123456789abcdef0"
      cidr_block = "10.30.0.0/16"
    }
  }

  # Each subnet has an id of its own: the route table module refuses one subnet on two tables.
  override_resource {
    target = module.vpc.aws_subnet.this["vpc-ldo-euw2-default-ansible-001/private-a"]
    values = { id = "subnet-0123456789abcdef0" }
  }

  override_resource {
    target = module.vpc.aws_subnet.this["vpc-ldo-euw2-default-ansible-001/private-b"]
    values = { id = "subnet-0123456789abcdef1" }
  }

  override_resource {
    target = module.vpc.aws_subnet.this["vpc-ldo-euw2-default-ansible-001/public-a"]
    values = { id = "subnet-0123456789abcdef2" }
  }

  mock_resource "aws_internet_gateway" {
    defaults = {
      id = "igw-0123456789abcdef0"
    }
  }

  mock_resource "aws_route_table" {
    defaults = {
      id = "rtb-0123456789abcdef0"
    }
  }

  mock_resource "aws_security_group" {
    defaults = {
      id = "sg-0123456789abcdef0"
    }
  }

  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::s3-ldo-euw2-default-ansible-logs"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn       = "arn:aws:iam::111122223333:role/mocked"
      unique_id = "AROAEXAMPLEEXAMPLE123"
    }
  }

  mock_resource "aws_iam_instance_profile" {
    defaults = {
      arn = "arn:aws:iam::111122223333:instance-profile/mocked"
    }
  }

  mock_resource "aws_instance" {
    defaults = {
      id  = "i-0123456789abcdef0"
      arn = "arn:aws:ec2:eu-west-2:111122223333:instance/i-0123456789abcdef0"
    }
  }
}

# The committed config, as an apply that builds the servers and configures nothing.
run "committed_config" {
  command = plan

  override_module {
    target = module.s3
    outputs = {
      arns = { "s3-ldo-euw2-default-ansible-logs" = "arn:aws:s3:::s3-ldo-euw2-default-ansible-logs" }
    }
  }

  assert {
    condition     = output.configured == false && length(module.python) == 0 && length(module.roles) == 0
    error_message = "With configure left out nothing should be configured."
  }

  assert {
    condition     = length(module.ssm_session.ansible_hosts) == 0
    error_message = "With configure left out the session should give Ansible no hosts."
  }

  assert {
    condition = terraform_data.settings.input.servers == {
      app  = { os = "AmazonLinux2023", instance_type = "t4g.micro", image = null, zone = "a", key_delivery = "instance-connect" }
      data = { os = "AlmaLinux9", instance_type = "t4g.micro", image = null, zone = "b", key_delivery = "run-command" }
    }
    error_message = "The servers should be the ones in config/linux-ansible.yaml."
  }

  assert {
    condition     = sort(keys(module.ec2_instance.ids)) == tolist(["ec2-ldo-euw2-default-ansible-app", "ec2-ldo-euw2-default-ansible-data"])
    error_message = "Each server should be an instance named after it."
  }

  assert {
    condition     = output.servers["app"].zone == "eu-west-2a" && output.servers["data"].zone == "eu-west-2b"
    error_message = "The servers should be in the zones the config gives them."
  }

  assert {
    condition     = output.roles == ["libre_devops.python 1.1.0", "libre_devops.ssh_bootstrap 1.0.0"]
    error_message = "The roles should be libre_devops.python and then the ones in the config."
  }

  assert {
    condition     = length(module.nat_gateway.ids) == 1 && length(module.flow_log.ids) == 1
    error_message = "The VPC should have one NAT gateway and a flow log."
  }

  assert {
    condition     = sort(keys(module.route_table.ids)) == tolist(["rt-ldo-euw2-default-ansible-private-001", "rt-ldo-euw2-default-ansible-public-001"]) && length(module.route_table.association_ids) == 3
    error_message = "There should be a private and a public route table, with every subnet on one of them."
  }

  assert {
    condition     = keys(module.route_table.route_ids) == ["rt-ldo-euw2-default-ansible-public-001/internet"] && length(module.nat_gateway.route_ids) == 1
    error_message = "The public route table should lead to the internet gateway, and the private one to the NAT gateway."
  }

  assert {
    condition     = sort(keys(module.security_group.ids)) == tolist(["secgrp-ldo-euw2-default-ansible-servers"])
    error_message = "There should be one security group."
  }

  assert {
    condition     = output.protected == false && output.logs_bucket_name == "s3-ldo-euw2-default-ansible-logs" && output.vpc_name == "vpc-ldo-euw2-default-ansible-001"
    error_message = "The committed config is a stack that is built to be destroyed, with the stack's own names."
  }
}

# The same config, as the deploy workflow applies it.
run "committed_config_configured" {
  command = plan

  variables {
    configure = true
  }

  override_module {
    target = module.s3
    outputs = {
      arns = { "s3-ldo-euw2-default-ansible-logs" = "arn:aws:s3:::s3-ldo-euw2-default-ansible-logs" }
    }
  }

  assert {
    condition     = output.configured && length(module.python) == 1 && length(module.roles) == 1
    error_message = "With configure = true both role calls should be there."
  }

  assert {
    condition     = sort(keys(module.ssm_session.ansible_hosts)) == tolist(["app", "data"])
    error_message = "Every server should be a host of the session."
  }

  assert {
    condition     = output.servers["app"].user == "ec2-user" && output.servers["data"].user == "ec2-user"
    error_message = "Ansible should sign in as the user of each image."
  }

  assert {
    condition     = endswith(output.session_working_directory, "/.terraform/ssm-session/linux-ansible") && endswith(output.session_close_script, "/scripts/close.sh")
    error_message = "The session's working directory and close script should be where the deploy workflow looks for them."
  }
}

# The least a config can say: one server, and no role but libre_devops.python.
run "smallest" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/smallest"
    configure   = true
  }

  override_module {
    target = module.s3
    outputs = {
      arns = { "s3-ldo-euw2-default-ansible-logs" = "arn:aws:s3:::s3-ldo-euw2-default-ansible-logs" }
    }
  }

  assert {
    condition = terraform_data.settings.input.servers == {
      app = { os = "AmazonLinux2023", instance_type = "t4g.micro", image = null, zone = "a", key_delivery = "instance-connect" }
    }
    error_message = "A server with nothing written for it should get every default."
  }

  assert {
    condition     = terraform_data.settings.input.network == { cidr_block = "10.30.0.0/16", egress_ports = [443] }
    error_message = "A config without a network should get the default one."
  }

  assert {
    condition     = length(module.python) == 1 && length(module.roles) == 0 && output.roles == ["libre_devops.python 1.1.0"]
    error_message = "With no roles in the config only libre_devops.python should run."
  }

  assert {
    condition     = terraform_data.settings.input.ready_timeout == 600 && terraform_data.settings.input.session_timeout == 3600
    error_message = "A config without timeouts should get ten minutes and an hour."
  }
}

# Every key: a stack that stays, so the bucket module is planned as it is.
run "every_key" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/every-key"
    configure   = true
  }

  assert {
    condition = terraform_data.settings.input.servers == {
      db    = { os = "RHEL9", instance_type = "t4g.small", image = "RHEL-9.6.0_HVM-20250910-arm64-0-Hourly2-GP3", zone = "a", key_delivery = "run-command" }
      web-1 = { os = "Ubuntu24.04", instance_type = "t3.micro", image = null, zone = "b", key_delivery = "instance-connect" }
    }
    error_message = "The servers should be the ones in the fixture, with Run Command for an image without EC2 Instance Connect."
  }

  assert {
    condition     = module.ami.lookups["db"].name == "RHEL-9.6.0_HVM-20250910-arm64-0-Hourly2-GP3" && module.ami.lookups["web-1"].name == null
    error_message = "A server's image should reach the calculator as the one image to look up, and no image should mean the newest."
  }

  assert {
    condition     = output.protected && terraform_data.settings.input.network == { cidr_block = "10.44.0.0/20", egress_ports = [443, 80] }
    error_message = "The fixture is a protected stack with a network of its own."
  }

  assert {
    condition     = output.roles == ["libre_devops.python 1.1.0", "libre_devops.ssh_bootstrap 1.0.0", "libre_devops.openvox 1.0.0"]
    error_message = "The roles should run in the order of the fixture, after libre_devops.python."
  }

  assert {
    condition     = terraform_data.settings.input.ready_timeout == 300 && terraform_data.settings.input.session_timeout == 1800
    error_message = "The timeouts should be the ones in the fixture."
  }

  assert {
    condition     = module.tags.tags["Environment"] == "Tst" && module.tags.tags["Service"] == "fixture" && module.tags.tags["Application"] == "linux-ansible"
    error_message = "The tags in the fixture should reach the tags module, beside the stack's own."
  }

  assert {
    condition     = sort(keys(module.ec2_instance.ids)) == tolist(["ec2-ldo-euw2-default-ansible-db", "ec2-ldo-euw2-default-ansible-web-1"])
    error_message = "Each server should be an instance named after it."
  }
}

# What the schema lets through, or a plan without `just yaml` would meet, is refused by the plan.
run "refuses_a_role_without_a_version" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/unpinned-role"
  }

  override_module {
    target = module.s3
    outputs = {
      arns = { "s3-ldo-euw2-default-ansible-logs" = "arn:aws:s3:::s3-ldo-euw2-default-ansible-logs" }
    }
  }

  expect_failures = [terraform_data.settings]
}

run "refuses_a_server_name_that_is_no_instance_name" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/server-name"
  }

  override_module {
    target = module.s3
    outputs = {
      arns = { "s3-ldo-euw2-default-ansible-logs" = "arn:aws:s3:::s3-ldo-euw2-default-ansible-logs" }
    }
  }

  expect_failures = [terraform_data.settings]
}

run "refuses_a_third_zone" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/zone"
  }

  override_module {
    target = module.s3
    outputs = {
      arns = { "s3-ldo-euw2-default-ansible-logs" = "arn:aws:s3:::s3-ldo-euw2-default-ansible-logs" }
    }
  }

  expect_failures = [terraform_data.settings]
}

run "refuses_port_zero" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/port"
  }

  override_module {
    target = module.s3
    outputs = {
      arns = { "s3-ldo-euw2-default-ansible-logs" = "arn:aws:s3:::s3-ldo-euw2-default-ansible-logs" }
    }
  }

  expect_failures = [terraform_data.settings]
}
