# The stack with a mocked provider: the committed config, then the fixtures. Nothing here reaches
# AWS. Every run is a plan, with the mocked ids known at plan. The tls and archive providers are the
# real ones: they make a key, a certificate and a zip file on this machine only.
#
# A warning from a module's check fails a run, and a test can expect only the stack's own checks.
# So the fixtures are stacks that no module warns about (protected, with a certificate of your own),
# and the run of the committed config, which is built to be destroyed, puts made-up outputs in the
# place of the three modules that say so.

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
      name             = "al2023-ami-2023.12.20261219.0-kernel-6.18-arm64"
      architecture     = "arm64"
      root_device_name = "/dev/xvda"
    }
  }

  mock_data "aws_vpc_endpoint_service" {
    defaults = {
      vpc_endpoint_policy_supported = true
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
      cidr_block = "10.20.0.0/16"
    }
  }

  # Each subnet has an id of its own: the route table module refuses one subnet on two tables.
  override_resource {
    target = module.vpc.aws_subnet.this["vpc-ldo-euw2-default-web-001/private-a"]
    values = { id = "subnet-0123456789abcdef0" }
  }

  override_resource {
    target = module.vpc.aws_subnet.this["vpc-ldo-euw2-default-web-001/private-b"]
    values = { id = "subnet-0123456789abcdef1" }
  }

  override_resource {
    target = module.vpc.aws_subnet.this["vpc-ldo-euw2-default-web-001/public-a"]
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
      arn = "arn:aws:s3:::s3-ldo-euw2-default-web-logs"
    }
  }

  mock_resource "aws_ssm_parameter" {
    defaults = {
      arn     = "arn:aws:ssm:eu-west-2:111122223333:parameter/ldo/default/web/greeting"
      version = 1
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-west-2:111122223333:log-group:/ldo/default/web/probe"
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

  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:eu-west-2:111122223333:certificate/00000000-0000-0000-0000-000000000000"
    }
  }

  mock_resource "aws_lb" {
    defaults = {
      arn      = "arn:aws:elasticloadbalancing:eu-west-2:111122223333:loadbalancer/app/alb-ldo-euw2-default-web-001/0123456789abcdef"
      dns_name = "internal-alb-ldo-euw2-default-web-001-123456789.eu-west-2.elb.amazonaws.com"
    }
  }

  mock_resource "aws_lb_listener" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:eu-west-2:111122223333:listener/app/alb-ldo-euw2-default-web-001/0123456789abcdef/0123456789abcdef"
    }
  }

  mock_resource "aws_lb_target_group" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:eu-west-2:111122223333:targetgroup/tg-ldo-euw2-default-web-001/0123456789abcdef"
    }
  }

  mock_resource "aws_launch_template" {
    defaults = {
      arn            = "arn:aws:ec2:eu-west-2:111122223333:launch-template/lt-0123456789abcdef0"
      id             = "lt-0123456789abcdef0"
      latest_version = 1
    }
  }

  mock_resource "aws_autoscaling_group" {
    defaults = {
      arn = "arn:aws:autoscaling:eu-west-2:111122223333:autoScalingGroup:01234567-89ab-cdef-0123-456789abcdef:autoScalingGroupName/asg-ldo-euw2-default-web-001"
    }
  }

  mock_resource "aws_autoscaling_policy" {
    defaults = {
      arn = "arn:aws:autoscaling:eu-west-2:111122223333:scalingPolicy:01234567-89ab-cdef-0123-456789abcdef:autoScalingGroupName/asg-ldo-euw2-default-web-001:policyName/cpu"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn     = "arn:aws:lambda:eu-west-2:111122223333:function:lambda-ldo-euw2-default-web-probe"
      version = "1"
    }
  }
}

# The committed config: no way out of the VPC, a certificate the stack makes, and nothing protected.
run "committed_config" {
  command = plan

  override_module {
    target = module.acm
    outputs = {
      arns = { "acm-ldo-euw2-default-web-001" = "arn:aws:acm:eu-west-2:111122223333:certificate/00000000-0000-0000-0000-000000000000" }
    }
  }

  override_module {
    target = module.s3
    outputs = {
      arns = { "s3-ldo-euw2-default-web-logs" = "arn:aws:s3:::s3-ldo-euw2-default-web-logs" }
    }
  }

  override_module {
    target = module.lb
    outputs = {
      dns_names         = { "alb-ldo-euw2-default-web-001" = "internal-alb-ldo-euw2-default-web-001-123456789.eu-west-2.elb.amazonaws.com" }
      target_group_arns = { "tg-ldo-euw2-default-web-001" = "arn:aws:elasticloadbalancing:eu-west-2:111122223333:targetgroup/tg-ldo-euw2-default-web-001/0123456789abcdef" }
    }
  }

  expect_failures = [check.certificate_is_your_own]

  assert {
    condition     = output.egress == "endpoints" && length(module.vpc_endpoint) == 1
    error_message = "The committed config should reach Systems Manager through endpoints."
  }

  assert {
    condition     = sort(keys(module.vpc_endpoint[0].ids)) == tolist(["vpce-ldo-euw2-default-web-ec2messages", "vpce-ldo-euw2-default-web-ssm", "vpce-ldo-euw2-default-web-ssmmessages"])
    error_message = "There should be the three endpoints that Systems Manager uses."
  }

  assert {
    condition     = length(module.nat_gateway) == 0 && length(module.vpc.internet_gateway_ids) == 0
    error_message = "With endpoints there should be no NAT gateway and no internet gateway."
  }

  assert {
    condition     = length(module.route_table) == 0 && length(module.vpc.route_table_association_ids) == 0
    error_message = "With endpoints every subnet should stay on the VPC's main route table, which has no way out."
  }

  assert {
    condition     = length(module.flow_log.ids) == 1
    error_message = "The VPC should have a flow log."
  }

  assert {
    condition     = sort(keys(module.security_group.ids)) == tolist(["secgrp-ldo-euw2-default-web-alb", "secgrp-ldo-euw2-default-web-endpoints", "secgrp-ldo-euw2-default-web-instances", "secgrp-ldo-euw2-default-web-probe"])
    error_message = "There should be four security groups."
  }

  assert {
    condition     = output.certificate == "self-signed" && length(tls_self_signed_cert.web) == 1
    error_message = "With no certificate_id the stack should make a certificate."
  }

  assert {
    condition     = output.protected == false
    error_message = "The committed config is a stack that is built to be destroyed."
  }

  assert {
    condition     = terraform_data.settings.input.fleet == { instance_type = "t4g.nano", min_size = 2, max_size = 4, cpu_target = 50 }
    error_message = "The fleet should be the one in config/linux-web.yaml."
  }

  assert {
    condition     = output.autoscaling_group_name == "asg-ldo-euw2-default-web-001" && output.probe_function_name == "lambda-ldo-euw2-default-web-probe"
    error_message = "The names the check script works out should be the ones the stack gives."
  }

  assert {
    condition     = output.greeting_parameter_name == "/ldo/default/web/greeting" && output.logs_bucket_name == "s3-ldo-euw2-default-web-logs"
    error_message = "The parameter and the bucket should have the stack's own names."
  }
}

# A stack that stays, with no way out of its VPC: no module has anything to warn about.
run "no_way_out" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/no-way-out"
  }

  assert {
    condition     = output.protected && output.egress == "endpoints" && output.certificate == "your own"
    error_message = "The fixture is a protected stack with endpoints and a certificate of its own."
  }

  assert {
    condition     = terraform_data.settings.input.network == { cidr_block = "10.20.0.0/16", egress = "endpoints" }
    error_message = "A config that leaves the range of the VPC out should get the default one."
  }

  assert {
    condition     = length(tls_private_key.web) == 0 && length(module.acm) == 0
    error_message = "With a certificate_id the stack should make no certificate and no key."
  }

  assert {
    condition     = local.certificate_arn == "arn:aws:acm:eu-west-2:111122223333:certificate/12345678-1234-1234-1234-123456789012"
    error_message = "The certificate's ARN should be made from its id, in the account and Region of the stack."
  }

  assert {
    condition     = output.load_balancer_dns_name == "internal-alb-ldo-euw2-default-web-001-123456789.eu-west-2.elb.amazonaws.com"
    error_message = "The load balancer's DNS name should be an output."
  }
}

# Every key: a NAT gateway where the other fixture has endpoints.
run "every_key" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/every-key"
  }

  assert {
    condition     = output.egress == "nat" && length(module.vpc_endpoint) == 0
    error_message = "With egress = nat there should be no endpoints."
  }

  assert {
    condition     = length(module.nat_gateway[0].ids) == 1 && length(module.vpc.internet_gateway_ids) == 1
    error_message = "With egress = nat there should be one NAT gateway and an internet gateway."
  }

  assert {
    condition     = sort(keys(module.route_table[0].ids)) == tolist(["rt-ldo-euw2-default-web-private-001", "rt-ldo-euw2-default-web-public-001"]) && length(module.route_table[0].association_ids) == 3
    error_message = "With egress = nat there should be a private and a public route table, with every subnet on one of them."
  }

  assert {
    condition     = keys(module.route_table[0].route_ids) == ["rt-ldo-euw2-default-web-public-001/internet"] && length(module.nat_gateway[0].route_ids) == 1
    error_message = "The public route table should lead to the internet gateway, and the private one to the NAT gateway."
  }

  assert {
    condition     = sort(keys(module.security_group.ids)) == tolist(["secgrp-ldo-euw2-default-web-alb", "secgrp-ldo-euw2-default-web-instances", "secgrp-ldo-euw2-default-web-probe"])
    error_message = "With egress = nat there should be no security group for endpoints."
  }

  assert {
    condition     = terraform_data.settings.input.fleet == { instance_type = "t3.micro", min_size = 2, max_size = 3, cpu_target = 65.5 }
    error_message = "The fleet should be the one in the fixture."
  }

  assert {
    condition     = module.tags.tags["Environment"] == "Tst" && module.tags.tags["Service"] == "fixture"
    error_message = "The tags in the fixture should reach the tags module."
  }
}

# What the schema lets through, or a plan without `just yaml` would meet, is refused by the plan.
run "refuses_an_unknown_egress" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/egress"
  }

  expect_failures = [terraform_data.settings]
}

run "refuses_a_fleet_of_none" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/sizes"
  }

  expect_failures = [terraform_data.settings, check.fleet_spans_two_zones]
}

run "refuses_a_certificate_without_its_name" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/certificate-without-name"
  }

  expect_failures = [terraform_data.settings]
}
