# A web service on Linux that nothing outside its VPC can reach: an Auto Scaling group of Amazon
# Linux 2023 instances behind an internal application load balancer on HTTPS. The instances have no
# public address and no SSH key, and are managed through AWS Systems Manager. A Lambda function
# inside the VPC asks the load balancer for the page, which is how a deployment is checked.

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

# The zones of the Region that every account has: Local Zones, which are opted in to, are left out.
data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

# The newest Amazon Linux 2023 image, for the processor of the instance type: arm64 for a Graviton
# type, x86_64 for the others. A new image changes the launch template at the next deployment, and
# the group then replaces its instances one after the other.
module "ami" {
  source  = "libre-devops/ami-calculator/aws"
  version = "~> 6.0"

  images = {
    fleet = { os = "AmazonLinux2023", instance_type = local.fleet.instance_type, region = local.region }
  }
}

locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  config_path  = abspath(var.config_path)
  config_files = [for f in fileset(local.config_path, "**/*.{yaml,yml}") : yamldecode(file("${local.config_path}/${f}"))]

  # Every file's keys, gathered into one map for each section. The same key in two files fails the
  # plan, where merge() would quietly keep the last.
  config = {
    for section in ["tags", "stack", "network", "fleet", "page", "listener"] : section => {
      for entry in flatten([
        for f in local.config_files : [for key, value in try(f[section], {}) : { key = key, value = value }]
      ]) : entry.key => entry.value
    }
  }

  # What the YAML leaves out.
  protected = try(local.config.stack.protected, false)

  network = {
    cidr_block = try(local.config.network.cidr_block, "10.20.0.0/16")
    egress     = try(local.config.network.egress, "endpoints")
  }

  fleet = {
    instance_type = try(local.config.fleet.instance_type, "t4g.nano")
    min_size      = try(local.config.fleet.min_size, 2)
    max_size      = try(local.config.fleet.max_size, 4)
    cpu_target    = try(local.config.fleet.cpu_target, 50)
  }

  greeting       = try(local.config.page.greeting, "Hello from Libre DevOps")
  server_name    = try(local.config.listener.server_name, "web.libredevops.internal")
  certificate_id = try(local.config.listener.certificate_id, null)

  # A number that is another one for another greeting: the version of the write-only parameter, and
  # a line in the instances' start script, so that a new greeting is a new launch template.
  greeting_version = parseint(substr(sha256(local.greeting), 0, 7), 16)

  nat         = local.network.egress == "nat"
  self_signed = local.certificate_id == null
  zones       = slice(data.aws_availability_zones.available.names, 0, 2)

  # A private subnet in each zone. What runs in them, and their route table, go by these names.
  private_subnet_names = ["private-a", "private-b"]

  # Everything the stack names has "web" in its name, so it never meets a module's own test in the
  # same account. The names of a load balancer and of a target group are up to 32 characters.
  stem             = "${var.short}-${var.loc}-${terraform.workspace}-web"
  vpc_name         = "vpc-${local.stem}-001"
  alb_name         = "alb-${local.stem}-001"
  tg_name          = "tg-${local.stem}-001"
  asg_name         = "asg-${local.stem}-001"
  certificate_name = "acm-${local.stem}-001"
  probe_name       = "lambda-${local.stem}-probe"
  logs_bucket      = "s3-${local.stem}-logs"
  eip_name         = "eip-${local.stem}-nat-001"
  nat_name         = "nat-${local.stem}-001"
  public_table     = "rt-${local.stem}-public-001"
  private_table    = "rt-${local.stem}-private-001"
  flow_log_name    = "fl-${local.stem}-001"

  # AWS refuses a group name that begins sg-, so these begin secgrp-.
  groups = {
    alb       = "secgrp-${local.stem}-alb"
    instances = "secgrp-${local.stem}-instances"
    endpoints = "secgrp-${local.stem}-endpoints"
    probe     = "secgrp-${local.stem}-probe"
  }

  instance_role      = "role-${var.short}-${terraform.workspace}-web-instances"
  probe_role         = "role-${var.short}-${terraform.workspace}-web-probe"
  probe_logs         = "/${var.short}/${terraform.workspace}/web/probe"
  greeting_parameter = "/${var.short}/${terraform.workspace}/web/greeting"

  vpc_id          = module.vpc.ids[local.vpc_name]
  vpc_cidr        = module.vpc.cidr_blocks[local.vpc_name]
  private_subnets = [for name in local.private_subnet_names : module.vpc.subnet_ids["${local.vpc_name}/${name}"]]

  logs_bucket_arn = "arn:${data.aws_partition.current.partition}:s3:::${local.logs_bucket}"

  # Lambda needs up to 20 minutes to delete the network interfaces of a function in a VPC, and
  # until then the subnets and the probe's security group cannot be deleted. The provider gives a
  # subnet 20 minutes, which a destroy comes within a minute of.
  probe_interface_timeouts = { delete = "45m" }

  # A certificate of your own is named by its id, so that no account number is written in the YAML.
  certificate_arn = local.self_signed ? one(module.acm[*].arns[local.certificate_name]) : "arn:${data.aws_partition.current.partition}:acm:${local.region}:${data.aws_caller_identity.current.account_id}:certificate/${local.certificate_id}"
}

# The settings as the stack reads them, so that a plan shows what the YAML came to, and a value
# that no module would refuse stops the plan here.
resource "terraform_data" "settings" {
  input = {
    protected   = local.protected
    network     = local.network
    fleet       = local.fleet
    server_name = local.server_name
    certificate = local.self_signed ? "self-signed" : "your own"
  }

  lifecycle {
    precondition {
      condition     = contains(["endpoints", "nat"], local.network.egress)
      error_message = "network.egress is endpoints or nat."
    }

    precondition {
      condition     = local.fleet.min_size >= 1
      error_message = "fleet.min_size is 1 or more: the deployment waits for that many instances to answer."
    }

    precondition {
      condition     = local.fleet.cpu_target >= 10 && local.fleet.cpu_target <= 90
      error_message = "fleet.cpu_target is a percentage from 10 to 90."
    }

    precondition {
      condition     = local.self_signed || can(local.config.listener.server_name)
      error_message = "listener.certificate_id needs listener.server_name: a name the certificate is for, which the probe asks for."
    }
  }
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

  # A tag that changes at every plan would show everything as changed each time.
  include_timestamp_tags = false

  additional_tags = merge(
    { Application = "linux-web", ManagedBy = "Terraform" },
    try(local.config.tags.additional_tags, {}),
  )
}

# Takes the VPC's flow logs and the load balancer's access logs, and keeps them for 30 days. The
# policy lets the two AWS services that deliver them write under AWSLogs/<account>/, for this account
# only. Encryption is SSE-S3, the only kind a load balancer writes to. A stack that is not protected
# is destroyed with the logs in its bucket.
module "s3" {
  source  = "libre-devops/s3-bucket/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  buckets = {
    (local.logs_bucket) = {
      force_destroy = !local.protected

      policy_statements = concat(module.flow_log.bucket_policy_statements[local.flow_log_name], [
        {
          sid        = "LoadBalancerAccessLogs"
          actions    = ["s3:PutObject"]
          resources  = ["${local.logs_bucket_arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]
          principals = [{ type = "Service", identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"] }]
          conditions = [{
            test     = "ArnLike"
            variable = "aws:SourceArn"
            values   = ["arn:${data.aws_partition.current.partition}:elasticloadbalancing:${local.region}:${data.aws_caller_identity.current.account_id}:loadbalancer/*"]
          }]
        },
      ])

      lifecycle_rules = [{
        id                            = "expire-logs"
        expiration                    = { days = 30 }
        noncurrent_version_expiration = { noncurrent_days = 7 }
      }]
    }
  }
}

# Two private subnets in two zones. With egress = nat there is a public subnet as well, for the NAT
# gateway that is the private subnets' way out.
module "vpc" {
  source  = "libre-devops/vpc/aws"
  version = "~> 6.2"

  region = local.region
  tags   = module.tags.tags

  vpcs = {
    (local.vpc_name) = {
      cidr_block       = local.network.cidr_block
      internet_gateway = local.nat

      subnets = merge(
        {
          for index, name in local.private_subnet_names : name => {
            cidr_block        = cidrsubnet(local.network.cidr_block, 8, index)
            availability_zone = local.zones[index]
            timeouts          = local.probe_interface_timeouts
          }
        },
        {
          for name, subnet in {
            "public-a" = { cidr_block = cidrsubnet(local.network.cidr_block, 8, 100), availability_zone = local.zones[0] }
          } : name => subnet if local.nat
        },
      )
    }
  }
}

# With egress = nat: the public route table leads to the internet gateway, for the NAT gateway and
# nothing else, and the NAT gateway's module writes the private one's way out. With egress = endpoints
# no subnet needs a route, so they stay on the VPC's main route table, which is kept empty.
module "route_table" {
  count = local.nat ? 1 : 0

  source  = "libre-devops/route-table/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  route_tables = {
    (local.private_table) = {
      vpc_id              = local.vpc_id
      subnet_associations = { for name in local.private_subnet_names : name => module.vpc.subnet_ids["${local.vpc_name}/${name}"] }
    }

    (local.public_table) = {
      vpc_id              = local.vpc_id
      subnet_associations = { "public-a" = module.vpc.subnet_ids["${local.vpc_name}/public-a"] }

      routes = {
        internet = { destination_cidr_block = "0.0.0.0/0", gateway_id = module.vpc.internet_gateway_ids[local.vpc_name] }
      }
    }
  }
}

# With egress = nat: the address that the servers are seen from, as a resource of its own.
module "elastic_ip" {
  count = local.nat ? 1 : 0

  source  = "libre-devops/elastic-ip/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  elastic_ips = {
    (local.eip_name) = { purpose = "Way out of ${local.nat_name}" }
  }
}

# With egress = nat: one public NAT gateway in the public subnet, and the private route table's
# route to it.
module "nat_gateway" {
  count = local.nat ? 1 : 0

  source  = "libre-devops/nat-gateway/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  nat_gateways = {
    (local.nat_name) = {
      subnet_id       = module.vpc.subnet_ids["${local.vpc_name}/public-a"]
      allocation_id   = module.elastic_ip[0].allocation_ids[local.eip_name]
      route_table_ids = { private = module.route_table[0].ids[local.private_table] }
    }
  }

  # AWS refuses the gateway until the internet gateway is there, and keeps that one while this one is.
  depends_on = [module.vpc]
}

# Every connection of the VPC, accepted or refused, to the logs bucket. The bucket's ARN is written
# from its name, because the bucket's policy comes from this module: wait_for has the flow log wait
# for the bucket and that policy.
module "flow_log" {
  source  = "libre-devops/flow-log/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  flow_logs = {
    (local.flow_log_name) = {
      vpc_id               = local.vpc_id
      log_destination      = local.logs_bucket_arn
      log_destination_type = "s3"
    }
  }

  wait_for = module.s3.policies
}

# Each group lets through only what the next one needs. Nothing comes in from outside the VPC.
module "security_group" {
  source  = "libre-devops/security-group/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  security_groups = merge(
    {
      (local.groups.alb) = {
        vpc_id      = local.vpc_id
        description = "Load balancer of the web service"

        ingress = {
          https = { cidr_ipv4 = local.vpc_cidr, port = 443, description = "HTTPS from the VPC" }
          http  = { cidr_ipv4 = local.vpc_cidr, port = 80, description = "HTTP from the VPC, for the redirect" }
        }

        egress = {
          web = { security_group = local.groups.instances, port = 8080, description = "HTTP to the instances" }
        }
      }

      (local.groups.instances) = {
        vpc_id      = local.vpc_id
        description = "Instances of the web service"

        ingress = {
          web = { security_group = local.groups.alb, port = 8080, description = "HTTP from the load balancer" }
        }

        egress = {
          https = {
            cidr_ipv4      = local.nat ? "0.0.0.0/0" : null
            security_group = local.nat ? null : local.groups.endpoints
            port           = 443
            description    = local.nat ? "HTTPS to AWS and the internet" : "HTTPS to the Systems Manager endpoints"
          }
        }
      }

      (local.groups.probe) = {
        vpc_id      = local.vpc_id
        description = "Probe of the web service"
        timeouts    = local.probe_interface_timeouts

        egress = {
          https = { security_group = local.groups.alb, port = 443, description = "HTTPS to the load balancer" }
          http  = { security_group = local.groups.alb, port = 80, description = "HTTP to the load balancer, to see the redirect" }
        }
      }
    },
    {
      for name, group in {
        (local.groups.endpoints) = {
          vpc_id      = local.vpc_id
          description = "Systems Manager endpoints"

          ingress = {
            https = { security_group = local.groups.instances, port = 443, description = "HTTPS from the instances" }
          }
        }
      } : name => group if !local.nat
    },
  )
}

# What Systems Manager needs to reach an instance in a VPC with no way out. Each endpoint lets
# through only the credentials of this account, which is the module's default.
module "vpc_endpoint" {
  count = local.nat ? 0 : 1

  source  = "libre-devops/vpc-endpoint/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  vpc_endpoints = {
    for service in ["ssm", "ssmmessages", "ec2messages"] : "vpce-${local.stem}-${service}" => {
      service            = service
      vpc_id             = local.vpc_id
      subnet_ids         = local.private_subnets
      security_group_ids = [module.security_group.ids[local.groups.endpoints]]
    }
  }
}

# What the page says, encrypted with the account's key for Parameter Store. An instance reads it
# when it starts. The value is write-only, so it is not in the state, and it is sent again when its
# version changes.
module "ssm_parameter" {
  source  = "libre-devops/ssm-parameter/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  parameters = {
    (local.greeting_parameter) = {
      description      = "What the page of the web service says."
      value_wo_version = local.greeting_version
    }
  }

  values_wo = {
    (local.greeting_parameter) = local.greeting
  }
}

module "logs" {
  source  = "libre-devops/cloudwatch-log-group/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  log_groups = {
    (local.probe_logs) = { retention_in_days = 30 }
  }
}

module "iam_role" {
  source  = "libre-devops/iam-role/aws"
  version = "~> 6.0"

  tags = module.tags.tags

  roles = {
    # Systems Manager manages the instances with this role, and they read the greeting with it.
    (local.instance_role) = {
      description         = "Instances of ${local.asg_name}."
      trust               = { services = ["ec2.amazonaws.com"] }
      managed_policy_arns = ["arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"]
      instance_profile    = true

      inline_policies = {
        read-parameters = { json = module.ssm_parameter.read_policy_json }
      }
    }

    # A function in a VPC makes network interfaces there, which this AWS policy allows, with its logs.
    (local.probe_role) = {
      description         = "Execution role of ${local.probe_name}."
      trust               = { services = ["lambda.amazonaws.com"] }
      managed_policy_arns = ["arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"]
    }
  }
}

# A self-signed certificate, so that the stack needs no domain. Its key is in the state, because
# tls_private_key keeps it there. With listener.certificate_id in the YAML none of this is made.
resource "tls_private_key" "web" {
  count = local.self_signed ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "web" {
  count = local.self_signed ? 1 : 0

  private_key_pem = tls_private_key.web[0].private_key_pem

  subject {
    common_name = local.server_name
  }

  dns_names             = [local.server_name]
  validity_period_hours = 8760
  early_renewal_hours   = 720
  allowed_uses          = ["digital_signature", "key_encipherment", "server_auth"]
}

module "acm" {
  count = local.self_signed ? 1 : 0

  source  = "libre-devops/acm-certificate/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  certificates = {
    (local.certificate_name) = {
      certificate_body       = tls_self_signed_cert.web[0].cert_pem
      private_key_wo_version = 1
    }
  }

  # Write-only, so the module does not store it a second time.
  private_keys = {
    (local.certificate_name) = tls_private_key.web[0].private_key_pem
  }
}

# Internal, HTTPS on TLS 1.2 and 1.3, and plain HTTP only as a redirect: all the module's defaults.
module "lb" {
  source  = "libre-devops/lb/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  # The Auto Scaling group registers its instances, so there are no targets here. An instance counts
  # as well after two answers ten seconds apart, where the default takes two and a half minutes.
  target_groups = {
    (local.tg_name) = {
      port                 = 8080
      vpc_id               = local.vpc_id
      deregistration_delay = 30

      health_check = {
        path                = "/status.json"
        interval            = 10
        timeout             = 5
        healthy_threshold   = 2
        unhealthy_threshold = 2
      }
    }
  }

  load_balancers = {
    (local.alb_name) = {
      subnets         = local.private_subnets
      security_groups = [module.security_group.ids[local.groups.alb]]

      access_logs                = { bucket = local.logs_bucket }
      enable_deletion_protection = local.protected

      listeners = {
        https = {
          certificate_arn = local.certificate_arn
          forward         = { target_group = local.tg_name }
        }
      }
    }
  }

  # Elastic Load Balancing writes a test file when logs are turned on, so the bucket's policy has to
  # be there first.
  depends_on = [module.s3]
}

# IMDSv2 only, encrypted disks, no public address and no SSH key are the module's defaults. A change
# to the launch template starts an instance refresh, which replaces the instances a few at a time.
module "autoscaling_group" {
  source  = "libre-devops/autoscaling-group/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  autoscaling_groups = {
    (local.asg_name) = {
      min_size            = local.fleet.min_size
      max_size            = local.fleet.max_size
      vpc_zone_identifier = local.private_subnets

      # The apply is done when this many instances answer the load balancer's health check.
      target_group_arns     = [module.lb.target_group_arns[local.tg_name]]
      wait_for_elb_capacity = local.fleet.min_size

      launch_template = {
        image_id               = module.ami.ids["fleet"]
        instance_type          = local.fleet.instance_type
        vpc_security_group_ids = [module.security_group.ids[local.groups.instances]]
        iam_instance_profile   = module.iam_role.instance_profile_names[local.instance_role]
        role                   = { create = false }

        # Given, so that nothing about the image has to be read while other parts of the stack change.
        root_block_device = { device_name = module.ami.root_device_names["fleet"] }

        user_data = templatefile("${path.module}/files/user-data.sh.tftpl", {
          region             = local.region
          greeting_parameter = local.greeting_parameter
          greeting_version   = local.greeting_version
        })
      }

      # An instance that has just started is busy with its user data. Its CPU counts after this time.
      default_instance_warmup = 60

      scaling_policies = {
        cpu = {
          target_tracking_configuration = {
            target_value                    = local.fleet.cpu_target
            predefined_metric_specification = { predefined_metric_type = "ASGAverageCPUUtilization" }
          }
        }
      }
    }
  }

  # The way to Systems Manager, the role's policies and the greeting have to be there when the first
  # instance starts.
  depends_on = [module.vpc, module.route_table, module.nat_gateway, module.vpc_endpoint, module.security_group, module.iam_role, module.ssm_parameter]
}

# The probe is one file of Python with nothing to install.
data "archive_file" "probe" {
  type        = "zip"
  source_file = "${path.module}/files/probe.py"
  output_path = "${path.module}/.build/probe.zip"
}

# Asks the load balancer for the page from inside the VPC, the only place it can be asked from.
module "lambda_function" {
  source  = "libre-devops/lambda-function/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  functions = {
    (local.probe_name) = {
      description    = "Asks the load balancer of the web service for its page."
      role_arn       = module.iam_role.arns[local.probe_role]
      role           = { create = false }
      filename       = data.archive_file.probe.output_path
      runtime        = "python3.14"
      handler        = "probe.handler"
      timeout        = 60
      logging_config = { log_group = module.logs.names[local.probe_logs] }

      vpc_config = {
        subnet_ids         = local.private_subnets
        security_group_ids = [module.security_group.ids[local.groups.probe]]
      }

      # A certificate is public. The probe trusts this one and no other when the stack made it, and
      # the certificate authorities that Python knows when the certificate is your own.
      environment = {
        variables = {
          TARGET_HOST    = module.lb.dns_names[local.alb_name]
          SERVER_NAME    = local.server_name
          CA_CERTIFICATE = local.self_signed ? tls_self_signed_cert.web[0].cert_pem : ""
        }
      }
    }
  }

  # The role's policy has to be attached before Lambda makes the function's network interfaces.
  depends_on = [module.iam_role]
}
