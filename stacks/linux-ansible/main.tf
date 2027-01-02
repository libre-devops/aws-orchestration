# Private Linux servers, configured by Ansible roles from Galaxy in the apply that builds them. The
# servers have no public address, no SSH key and no inbound rule. With configure = true the roles
# reach them through an SSH session that AWS Systems Manager Session Manager carries: the apply
# opens it, runs the roles and closes it.

data "aws_partition" "current" {}

# The zones of the Region that every account has: Local Zones, which are opted in to, are left out.
data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  config_path  = abspath(var.config_path)
  config_files = [for f in fileset(local.config_path, "**/*.{yaml,yml}") : yamldecode(file("${local.config_path}/${f}"))]

  # Every file's keys, gathered into one map for each section. The same key in two files fails the
  # plan, where merge() would quietly keep the last.
  config = {
    for section in ["tags", "stack", "network", "servers", "configure"] : section => {
      for entry in flatten([
        for f in local.config_files : [for key, value in try(f[section], {}) : { key = key, value = value }]
      ]) : entry.key => entry.value
    }
  }

  # What the YAML leaves out.
  protected = try(local.config.stack.protected, false)

  network = {
    cidr_block   = try(local.config.network.cidr_block, "10.30.0.0/16")
    egress_ports = try(local.config.network.egress_ports, [443])
  }

  # The images that come with EC2 Instance Connect take the session's key that way. Every other one
  # is sent it with Run Command, which needs only SSM Agent.
  servers = {
    for name, server in local.config.servers : name => {
      os            = try(server.os, "AmazonLinux2023")
      instance_type = try(server.instance_type, "t4g.micro")
      image         = try(server.image, null)
      zone          = try(server.zone, "a")
      key_delivery = try(server.key_delivery, anytrue([
        for os in ["AmazonLinux2023", "Ubuntu"] : startswith(try(server.os, "AmazonLinux2023"), os)
      ]) && try(server.os, "AmazonLinux2023") != "AmazonLinux2023Minimal" ? "instance-connect" : "run-command")
    }
  }

  roles = [
    for role in try(local.config.configure.roles, []) : { name = role.name, version = try(role.version, null) }
  ]
  role_vars       = try(local.config.configure.vars, {})
  ready_timeout   = try(local.config.configure.ready_timeout, 600)
  session_timeout = try(local.config.configure.session_timeout, 3600)

  # The role that runs before the ones in the YAML.
  python_role = { name = "libre_devops.python", version = "1.1.0" }

  # A connection makes calls to AWS before SSH answers, so SSH gets a minute and not Ansible's 10
  # seconds.
  connection_vars = { ansible_ssh_timeout = 60 }

  zones = slice(data.aws_availability_zones.available.names, 0, 2)

  # Everything the stack names has "ansible" in its name, so it never meets another stack or a
  # module's own test in the same account.
  stem          = "${var.short}-${var.loc}-${terraform.workspace}-ansible"
  vpc_name      = "vpc-${local.stem}-001"
  logs_bucket   = "s3-${local.stem}-logs"
  eip_name      = "eip-${local.stem}-nat-001"
  nat_name      = "nat-${local.stem}-001"
  public_table  = "rt-${local.stem}-public-001"
  private_table = "rt-${local.stem}-private-001"
  flow_log_name = "fl-${local.stem}-001"
  server_role   = "role-${var.short}-${terraform.workspace}-ansible-servers"
  server_names  = { for name in keys(local.servers) : name => "ec2-${local.stem}-${name}" }

  # AWS refuses a group name that begins sg-, so this one begins secgrp-.
  server_group = "secgrp-${local.stem}-servers"

  vpc_id          = module.vpc.ids[local.vpc_name]
  logs_bucket_arn = "arn:${data.aws_partition.current.partition}:s3:::${local.logs_bucket}"
}

# The settings as the stack reads them, so that a plan shows what the YAML came to, and a value
# that no module would refuse stops the plan here.
resource "terraform_data" "settings" {
  input = {
    protected       = local.protected
    network         = local.network
    servers         = local.servers
    roles           = concat([local.python_role], local.roles)
    ready_timeout   = local.ready_timeout
    session_timeout = local.session_timeout
  }

  lifecycle {
    precondition {
      condition     = alltrue([for name in keys(local.servers) : can(regex("^[a-z][a-z0-9-]{0,15}$", name))])
      error_message = "A server's name is 1 to 16 lowercase letters, digits and dashes, starting with a letter: it is part of the instance's name."
    }

    precondition {
      condition     = alltrue([for server in values(local.servers) : contains(["a", "b"], server.zone)])
      error_message = "A server's zone is a or b: the stack has a subnet in two Availability Zones."
    }

    precondition {
      condition     = alltrue([for role in local.roles : role.version != null])
      error_message = "Every role in configure.roles needs a version. Without one a server gets whatever Galaxy has on the day."
    }

    precondition {
      condition     = length(local.network.egress_ports) > 0 && alltrue([for port in local.network.egress_ports : port >= 1 && port <= 65535 && floor(port) == port])
      error_message = "network.egress_ports is at least one port from 1 to 65535. Systems Manager needs 443."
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
    { Application = "linux-ansible", ManagedBy = "Terraform" },
    try(local.config.tags.additional_tags, {}),
  )
}

# The image of each server: the newest one of its operating system for the processor of its
# instance type, or the one the YAML names. It also says which user the image signs in as.
module "ami" {
  source  = "libre-devops/ami-calculator/aws"
  version = "~> 6.0"

  images = {
    for name, server in local.servers : name => { os = server.os, instance_type = server.instance_type, name = server.image, region = local.region }
  }
}

# Takes the VPC's flow logs and keeps them for 30 days. The policy lets the service that delivers
# them write under AWSLogs/<account>/, for this account only. A stack that is not protected is
# destroyed with the logs in its bucket.
module "s3" {
  source  = "libre-devops/s3-bucket/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  buckets = {
    (local.logs_bucket) = {
      force_destroy = !local.protected

      policy_statements = module.flow_log.bucket_policy_statements[local.flow_log_name]

      lifecycle_rules = [{
        id                            = "expire-logs"
        expiration                    = { days = 30 }
        noncurrent_version_expiration = { noncurrent_days = 7 }
      }]
    }
  }
}

# Two private subnets in two zones for the servers, and a public subnet for the NAT gateway that is
# their way out: to Systems Manager, and to the package repositories the roles install from.
module "vpc" {
  source  = "libre-devops/vpc/aws"
  version = "~> 6.2"

  region = local.region
  tags   = module.tags.tags

  vpcs = {
    (local.vpc_name) = {
      cidr_block       = local.network.cidr_block
      internet_gateway = true

      subnets = {
        "private-a" = { cidr_block = cidrsubnet(local.network.cidr_block, 8, 0), availability_zone = local.zones[0] }
        "private-b" = { cidr_block = cidrsubnet(local.network.cidr_block, 8, 1), availability_zone = local.zones[1] }
        "public-a"  = { cidr_block = cidrsubnet(local.network.cidr_block, 8, 100), availability_zone = local.zones[0] }
      }
    }
  }
}

# The public route table leads to the internet gateway, for the NAT gateway and nothing else. The
# NAT gateway's module writes the private one's way out.
module "route_table" {
  source  = "libre-devops/route-table/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  route_tables = {
    (local.private_table) = {
      vpc_id = local.vpc_id

      subnet_associations = {
        "private-a" = module.vpc.subnet_ids["${local.vpc_name}/private-a"]
        "private-b" = module.vpc.subnet_ids["${local.vpc_name}/private-b"]
      }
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

# The address that the servers are seen from, as a resource of its own: it outlives the gateway.
module "elastic_ip" {
  source  = "libre-devops/elastic-ip/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  elastic_ips = {
    (local.eip_name) = { purpose = "Way out of ${local.nat_name}" }
  }
}

# One public NAT gateway in the public subnet, and the private route table's route to it.
module "nat_gateway" {
  source  = "libre-devops/nat-gateway/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  nat_gateways = {
    (local.nat_name) = {
      subnet_id       = module.vpc.subnet_ids["${local.vpc_name}/public-a"]
      allocation_id   = module.elastic_ip.allocation_ids[local.eip_name]
      route_table_ids = { private = module.route_table.ids[local.private_table] }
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

# Nothing comes in: SSM Agent connects out to Systems Manager, and a session arrives that way.
module "security_group" {
  source  = "libre-devops/security-group/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  security_groups = {
    (local.server_group) = {
      vpc_id      = local.vpc_id
      description = "Servers that Ansible configures: nothing in"

      egress = {
        for port in local.network.egress_ports : "tcp-${port}" => {
          cidr_ipv4   = "0.0.0.0/0"
          port        = port
          description = port == 443 ? "HTTPS to Systems Manager and the package repositories" : "Port ${port} to the internet"
        }
      }
    }
  }
}

# What lets Systems Manager manage the servers, which is all a session needs of them.
module "iam_role" {
  source  = "libre-devops/iam-role/aws"
  version = "~> 6.0"

  tags = module.tags.tags

  roles = {
    (local.server_role) = {
      description         = "Lets Systems Manager manage the servers of ${local.vpc_name}."
      trust               = { services = ["ec2.amazonaws.com"] }
      managed_policy_arns = ["arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"]
      instance_profile    = true
    }
  }
}

# The servers: no public address, no SSH key and no way in. In a protected stack EC2 refuses to
# terminate them.
module "ec2_instance" {
  source  = "libre-devops/ec2-instance/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  instances = {
    for name, server in local.servers : local.server_names[name] => {
      ami                     = module.ami.ids[name]
      instance_type           = server.instance_type
      subnet_id               = module.vpc.subnet_ids["${local.vpc_name}/private-${server.zone == "b" ? "b" : "a"}"]
      vpc_security_group_ids  = [module.security_group.ids[local.server_group]]
      iam_instance_profile    = module.iam_role.instance_profile_names[local.server_role]
      role                    = { create = false }
      disable_api_termination = local.protected
      tags                    = { Server = name }
    }
  }

  # The way out and the role's policy have to be there when SSM Agent first starts.
  depends_on = [module.vpc, module.route_table, module.nat_gateway, module.security_group, module.iam_role]
}

# The session: open for the length of the apply, and only when configure is true.
module "ssm_session" {
  source  = "libre-devops/ssm-session/aws"
  version = "~> 6.0"

  name      = "linux-ansible"
  configure = var.configure
  region    = local.region

  targets = {
    for name, server in local.servers : name => {
      id           = module.ec2_instance.ids[local.server_names[name]]
      user         = module.ami.default_users[name]
      key_delivery = server.key_delivery
      triggers     = { image = module.ami.ids[name] }
    }
  }

  ready_timeout   = local.ready_timeout
  session_timeout = local.session_timeout

  # Both role calls, so the session closes only once they have finished.
  close_after = [module.python[*].run_ids, module.roles[*].run_ids]
}

# First, on every server: a Python that Ansible can use. No facts are gathered, because gathering
# them needs that Python. count, because terraform-ansible-role needs at least one host and
# ansible_hosts is empty when configure is false.
module "python" {
  source  = "libre-devops/role/ansible"
  version = "~> 4.1"
  count   = var.configure ? 1 : 0

  name               = "python"
  roles              = [local.python_role]
  hosts              = module.ssm_session.ansible_hosts
  gather_facts       = false
  wait_for_ssh       = false
  run_on_every_apply = true

  vars = local.connection_vars
}

# Then the roles of the YAML, in its order, in one play on the same session.
module "roles" {
  source  = "libre-devops/role/ansible"
  version = "~> 4.1"
  count   = var.configure && length(local.roles) > 0 ? 1 : 0

  name               = "roles"
  roles              = local.roles
  hosts              = module.ssm_session.ansible_hosts
  wait_for_ssh       = false
  run_on_every_apply = true

  vars = merge(local.role_vars, local.connection_vars)

  depends_on = [module.python]
}
